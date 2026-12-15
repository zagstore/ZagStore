//! `zag-tvos`: native Apple TV transport, JSON on stdout.
//!
//!   zag-tvos discover [--seconds N]
//!   zag-tvos pair --target <name|identifier> [--replace] [--host-name NAME]
//!   zag-tvos inspect [--device <record id|name>]
//!   zag-tvos list
//!   zag-tvos keychain-migrate --device <record id|name>
//!   zag-tvos capabilities
//!   zag-tvos install --device ID --udid UDID --ipa PATH --sha256 HEX   (development builds only)
//!
//! Common options: --store DIR (pairing records), --seconds N (Bonjour window),
//! --keychain (read pairings whose secrets were moved to the login Keychain).
//! The PIN is read from the terminal (echo off) or one line of stdin, never
//! from arguments, and never printed.

use std::io::{BufRead, IsTerminal, Write};
use std::path::PathBuf;
use std::time::Duration;

use serde_json::{json, Value};
use zag_tvos::diagnostics::{self, Report};
use zag_tvos::discovery::{MANUAL_PAIRING, TUNNEL};
use zag_tvos::store::Store;
use zag_tvos::{session, Failure};

struct Args {
    command: String,
    target: Option<String>,
    device: Option<String>,
    host_name: String,
    store: Option<PathBuf>,
    seconds: u64,
    replace: bool,
    keychain: bool,
    udid: Option<String>,
    ipa: Option<PathBuf>,
    sha256: Option<String>,
    ui_pipe: bool,
    allow_existing_import: bool,
}

fn parse() -> Result<Args, String> {
    let mut raw = std::env::args().skip(1);
    let command = raw.next().ok_or("missing command: discover, pair, inspect or list")?;
    let mut args = Args {
        command, target: None, device: None, host_name: "Zag Loader".into(), store: None, seconds: 4, replace: false,
        keychain: false, udid: None, ipa: None, sha256: None, ui_pipe: false, allow_existing_import: false,
    };
    while let Some(flag) = raw.next() {
        let mut value = || raw.next().ok_or(format!("{flag} needs a value"));
        match flag.as_str() {
            "--target" => args.target = Some(value()?),
            "--device" => args.device = Some(value()?),
            "--host-name" => args.host_name = value()?,
            "--store" => args.store = Some(PathBuf::from(value()?)),
            "--seconds" => args.seconds = value()?.parse().ok().filter(|s| (1..=30).contains(s)).ok_or("--seconds must be 1-30")?,
            "--replace" => args.replace = true,
            "--keychain" => args.keychain = true,
            "--udid" => args.udid = Some(value()?),
            "--ipa" => args.ipa = Some(PathBuf::from(value()?)),
            "--sha256" => args.sha256 = Some(value()?),
            "--ui-pipe" => args.ui_pipe = true,
            "--allow-existing-import" => args.allow_existing_import = true,
            other => return Err(format!("unknown option {other}")),
        }
    }
    if args.allow_existing_import && args.command != "install" { return Err("--allow-existing-import requires install".into()); }
    if args.ui_pipe && !matches!(args.command.as_str(), "install" | "pair") { return Err("--ui-pipe requires install or pair".into()); }
    if args.host_name.is_empty() || args.host_name.len() > 64 {
        return Err("--host-name must be 1-64 bytes".into());
    }
    Ok(args)
}

/// Reads the PIN with terminal echo disabled where possible.
fn read_pin(ui_pipe: bool) -> Result<String, Failure> {
    if ui_pipe {
        let mut out = std::io::stdout().lock();
        writeln!(out, "{}", json!({"event":"pairing_pin_requested"}))
            .and_then(|_| out.flush())
            .map_err(|_| Failure::new("invalid_pin", "PIN request could not be delivered"))?;
    }
    let stdin = std::io::stdin();
    eprint!("Enter the PIN shown on the Apple TV: ");
    let _ = std::io::stderr().flush();
    let mut line = String::new();
    read_pin_line(&stdin, &mut line)?;
    Ok(line.trim().to_owned())
}

#[cfg(unix)]
fn read_pin_line(stdin: &std::io::Stdin, line: &mut String) -> Result<(), Failure> {
    let tty = stdin.is_terminal();
    let fd = libc::STDIN_FILENO;
    let mut saved: libc::termios = unsafe { std::mem::zeroed() };
    let restore = tty && unsafe { libc::tcgetattr(fd, &mut saved) } == 0;
    if restore {
        let mut quiet = saved;
        quiet.c_lflag &= !libc::ECHO;
        unsafe { libc::tcsetattr(fd, libc::TCSANOW, &quiet) };
    }
    let read = stdin.lock().take_line(line);
    if restore {
        unsafe { libc::tcsetattr(fd, libc::TCSANOW, &saved) };
        eprintln!();
    }
    read.map_err(|_| Failure::new("invalid_pin", "could not read the PIN"))?;
    Ok(())
}

#[cfg(windows)]
fn read_pin_line(stdin: &std::io::Stdin, line: &mut String) -> Result<(), Failure> {
    use std::ffi::c_void;

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetStdHandle(which: u32) -> *mut c_void;
        fn GetConsoleMode(console: *mut c_void, mode: *mut u32) -> i32;
        fn SetConsoleMode(console: *mut c_void, mode: u32) -> i32;
    }
    struct ConsoleEcho { console: *mut c_void, original: u32 }
    impl Drop for ConsoleEcho {
        fn drop(&mut self) {
            unsafe { SetConsoleMode(self.console, self.original) };
            eprintln!();
        }
    }
    let _restore = if stdin.is_terminal() {
        let console = unsafe { GetStdHandle((-10i32) as u32) }; // STD_INPUT_HANDLE
        let mut original = 0;
        if unsafe { GetConsoleMode(console, &mut original) } == 0
            || unsafe { SetConsoleMode(console, original & !4) } == 0 { // ENABLE_ECHO_INPUT
            return Err(Failure::new("invalid_pin", "could not disable PIN echo in the console"));
        }
        Some(ConsoleEcho { console, original })
    } else {
        None
    };
    stdin.lock().take_line(line).map_err(|_| Failure::new("invalid_pin", "could not read the PIN"))?;
    Ok(())
}

trait TakeLine {
    fn take_line(&mut self, line: &mut String) -> std::io::Result<usize>;
}
impl<R: BufRead> TakeLine for R {
    /// One line, at most 64 bytes.
    fn take_line(&mut self, line: &mut String) -> std::io::Result<usize> {
        use std::io::Read;
        self.by_ref().take(64).read_line(line)
    }
}

/// Reads the installation confirmation from the terminal only.
#[cfg(feature = "native-install-dev")]
fn read_confirmation(phrase: String, ui_pipe: bool) -> Result<String, Failure> {
    if ui_pipe {
        use std::io::Read;
        let mut out = std::io::stdout().lock();
        writeln!(out, "{}", json!({"event":"install_confirmation", "phrase":phrase}))
            .map_err(|_| Failure::new("not_confirmed", "confirmation pipe closed"))?;
        out.flush().map_err(|_| Failure::new("not_confirmed", "confirmation pipe closed"))?;
        drop(out);
        let mut line = String::new();
        std::io::stdin().lock().take(258).read_line(&mut line)
            .map_err(|_| Failure::new("not_confirmed", "confirmation pipe closed"))?;
        if !line.ends_with('\n') || line.len() > 257 {
            return Err(Failure::new("not_confirmed", "invalid confirmation"));
        }
        return Ok(line.trim_end_matches(['\r', '\n']).to_owned());
    }
    if !std::io::stdin().is_terminal() {
        return Err(Failure::new("not_confirmed", "installation must be confirmed on a terminal"));
    }
    eprintln!("Type exactly the following to install, or anything else to cancel:\n  {phrase}");
    eprint!("> ");
    let _ = std::io::stderr().flush();
    let mut line = String::new();
    std::io::stdin().lock().read_line(&mut line).map_err(|_| Failure::new("not_confirmed", "could not read the confirmation"))?;
    Ok(line.trim_end_matches(['\r', '\n']).to_owned())
}

async fn run(args: Args) -> Value {
    let window = Duration::from_secs(args.seconds);
    let open_store = || -> Result<Store, Failure> {
        let store = Store::open(match &args.store {
            Some(dir) => dir.clone(),
            None => Store::default_dir()?,
        })?;
        #[cfg(target_os = "macos")]
        if args.keychain {
            return Ok(store.with_vault(Box::new(zag_tvos::store::KeychainVault)));
        }
        Ok(store)
    };
    match args.command.as_str() {
        "discover" => {
            let mut report = Report::new("discover");
            let outcome = async {
                let pairing = report.stage("discovery", session::discover(MANUAL_PAIRING, window)).await?;
                let tunnel = report.stage("discovery_tunnel", session::discover(TUNNEL, window)).await?;
                report.set("manual_pairing", json!(pairing.iter().take(diagnostics::MAX_DEVICES).map(|s| s.summary()).collect::<Vec<_>>()));
                report.set("remotepairing_services", json!(tunnel.len()));
                Ok(())
            }
            .await;
            report.finish(outcome)
        }
        "pair" => {
            let mut report = Report::new("pair");
            let outcome = async {
                let target = args.target.as_deref().ok_or_else(|| Failure::new("invalid_argument", "pair needs --target"))?;
                let store = open_store()?;
                let ui_pipe = args.ui_pipe;
                let pin = move || async move { tokio::task::spawn_blocking(move || read_pin(ui_pipe)).await.map_err(|_| Failure::new("invalid_pin", "PIN entry stopped"))? };
                session::pair(&mut report, &store, target, &args.host_name, args.replace, window, pin).await.map(|_| ())
            }
            .await;
            report.finish(outcome)
        }
        "inspect" => {
            let mut report = Report::new("inspect");
            let outcome = async {
                let store = open_store()?;
                let record = session::find_record(&store, args.device.as_deref())?;
                session::inspect(&mut report, &store, &record, window).await
            }
            .await;
            report.finish(outcome)
        }
        "capabilities" => {
            let mut report = Report::new("capabilities");
            report.set("native_install_dev", json!(cfg!(feature = "native-install-dev")));
            report.set("tvos_app_extensions", json!(cfg!(feature = "native-install-dev")));
            report.set("tvos_import_updates", json!(cfg!(feature = "native-install-dev")));
            report.set("keychain", json!(cfg!(target_os = "macos")));
            if cfg!(windows) {
                report.set("windows_dpapi", json!(true));
            }
            report.finish(Ok(()))
        }
        "keychain-migrate" => {
            let mut report = Report::new("keychain-migrate");
            let outcome = (|| {
                #[cfg(not(target_os = "macos"))]
                return Err(Failure::new("unsupported_platform", "the Keychain vault needs macOS"));
                #[cfg(target_os = "macos")]
                {
                    let selector = args.device.as_deref().ok_or_else(|| Failure::new("invalid_argument", "keychain-migrate needs --device"))?;
                    let store = Store::open(match &args.store {
                        Some(dir) => dir.clone(),
                        None => Store::default_dir()?,
                    })?
                    .with_vault(Box::new(zag_tvos::store::KeychainVault));
                    let record = session::find_record(&store, Some(selector))?;
                    store.migrate_to_vault(&record.id())?;
                    report.set("record", record.summary());
                    report.set("vault", json!("macos-keychain"));
                    Ok(())
                }
            })();
            report.finish(outcome)
        }
        #[cfg(feature = "native-install-dev")]
        "install" => {
            let mut report = Report::new("install");
            let outcome = async {
                let missing = |flag: &str| Failure::new("invalid_argument", format!("install needs {flag}"));
                let device = args.device.as_deref().ok_or_else(|| missing("--device"))?;
                let udid = args.udid.as_deref().ok_or_else(|| missing("--udid"))?;
                let ipa = args.ipa.as_deref().ok_or_else(|| missing("--ipa"))?;
                let sha256 = args.sha256.as_deref().ok_or_else(|| missing("--sha256"))?;
                let store = open_store()?;
                let record = session::find_record(&store, Some(device))?;
                let ui_pipe = args.ui_pipe;
                let confirm = move |phrase: String| async move {
                    tokio::task::spawn_blocking(move || read_confirmation(phrase, ui_pipe)).await.map_err(|_| Failure::new("not_confirmed", "confirmation stopped"))?
                };
                let request = zag_tvos::install::Request { ipa, sha256, udid, allow_existing_import: args.allow_existing_import };
                zag_tvos::install::install(&mut report, &store, &record, window, request, confirm).await
            }
            .await;
            report.finish(outcome)
        }
        #[cfg(not(feature = "native-install-dev"))]
        "install" => Report::new("install").finish(Err(Failure::new("feature_disabled", "installation exists only in native-install-dev builds"))),
        "forget" => {
            let mut report = Report::new("forget");
            let outcome = (|| {
                let id = args.device.as_deref().ok_or_else(|| Failure::new("invalid_argument", "forget needs an exact --device record id"))?;
                let store = open_store()?;
                store.forget(id)?;
                report.set("forgotten_record", json!(id));
                Ok(())
            })();
            report.finish(outcome)
        }
        "list" => {
            let mut report = Report::new("list");
            let outcome = (|| {
                let store = open_store()?;
                let records: Vec<Value> = store
                    .list()?
                    .into_iter()
                    .map(|r| match r {
                        Ok(record) => {
                            let mut summary = record.summary();
                            // Saved identity for local UI deduplication only, never proof of trust.
                            summary["saved_udid"] = json!(record.peer.udid);
                            summary
                        },
                        Err((id, failure)) => json!({"id": diagnostics::field(&id), "error": failure.code}),
                    })
                    .collect();
                report.set("records", json!(records));
                Ok(())
            })();
            report.finish(outcome)
        }
        other => Report::new("usage").finish(Err(Failure::new("invalid_argument", format!("unknown command {}", diagnostics::field(other))))),
    }
}

fn main() {
    let args = match parse() {
        Ok(args) => args,
        Err(message) => {
            println!("{}", Report::new("usage").finish(Err(Failure::new("invalid_argument", message))));
            std::process::exit(2);
        }
    };
    let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().expect("tokio runtime");
    let report = runtime.block_on(run(args));
    println!("{}", serde_json::to_string_pretty(&report).expect("JSON"));
    // Do not wait for tunnel tasks to drain.
    runtime.shutdown_timeout(Duration::from_secs(1));
    std::process::exit(if report["ok"] == json!(true) { 0 } else { 1 });
}
