//! Interoperability of the IDeviceKit-Zag TLS-PSK client with OpenSSL 3's
//! `s_server`, the reference TLS 1.2 PSK implementation. A wrong PSK and a
//! correct one are both exercised; the correct one proves the client's server
//! Finished verification accepts a genuine peer.

use std::process::{Child, Command, Stdio};
use std::time::Duration;
use std::io::Read;

fn openssl() -> Option<String> {
    let candidates = if let Ok(executable) = std::env::var("ZAG_TEST_OPENSSL_EXE") {
        vec![executable]
    } else { match std::env::var("ZAG_OPENSSL_PREFIX") {
        Ok(prefix) => vec![format!("{prefix}/bin/openssl")],
        Err(_) => vec!["/opt/homebrew/opt/openssl@3/bin/openssl".into(), "/usr/local/opt/openssl@3/bin/openssl".into(), "openssl".into()],
    }};

    candidates.into_iter().find(|c| {
        Command::new(c).arg("version").output().is_ok_and(|o| o.stdout.starts_with(b"OpenSSL 3"))
    })
}

struct Server(Child);
impl Server {
    fn diagnostics(&mut self) -> String {
        let _ = self.0.kill();
        let status = self.0.wait();
        let mut stdout = String::new();
        let mut stderr = String::new();
        if let Some(stream) = self.0.stdout.as_mut() { let _ = stream.read_to_string(&mut stdout); }
        if let Some(stream) = self.0.stderr.as_mut() { let _ = stream.read_to_string(&mut stderr); }
        format!("OpenSSL server exit={:?}; stdout={stdout}; stderr={stderr}",
            status.ok().and_then(|status| status.code()))
    }
}
impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn start(openssl: &str, psk_hex: &str, cipher: &str) -> (Server, u16) {
    let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let child = Command::new(openssl)
        .args(["s_server", "-tls1_2", "-nocert", "-psk", psk_hex, "-psk_identity", "", "-cipher", cipher])
        .args(["-accept", &format!("127.0.0.1:{port}"), "-naccept", "1", "-msg", "-state"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    (Server(child), port)
}

async fn connect(port: u16, psk: &[u8]) -> Result<(), String> {
    for _ in 0..50 {
        if let Ok(stream) = tokio::net::TcpStream::connect(("127.0.0.1", port)).await {
            return tokio::time::timeout(Duration::from_secs(10), idevice::remote_pairing::tls_psk::tls_psk_handshake(stream, psk))
                .await
                .map_err(|_| "timeout".to_string())?
                .map(|_| ())
                .map_err(|e| format!("{e:?}"));
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    Err("server did not start".into())
}

#[tokio::test]
async fn handshake_interoperates_with_openssl_s_server() {
    let Some(openssl) = openssl() else {
        panic!("OpenSSL 3 is required for this test (set ZAG_OPENSSL_PREFIX)");
    };
    let psk = [0x5au8; 32];
    let hex: String = psk.iter().map(|b| format!("{b:02x}")).collect();
    for cipher in ["PSK-AES256-CBC-SHA384", "PSK-AES128-CBC-SHA"] {
        let (mut server, port) = start(&openssl, &hex, cipher);
        if let Err(error) = connect(port, &psk).await {
            panic!("{cipher}: {error}; {}", server.diagnostics());
        }

        let (mut server, port) = start(&openssl, &hex, cipher);
        assert!(connect(port, &[0xa5; 32]).await.is_err(), "{cipher}: wrong PSK must fail");
        let _ = server.diagnostics();
    }
}
