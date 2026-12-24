//! Interoperability of the IDeviceKit-Zag TLS-PSK client with OpenSSL 3's
//! `s_server`, the reference TLS 1.2 PSK implementation. A wrong PSK and a
//! correct one are both exercised; the correct one proves the client's server
//! Finished verification accepts a genuine peer.

use std::io::{BufRead, BufReader};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::{io, pin::Pin, task::{Context, Poll}};
use std::time::Duration;
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};

struct TracedStream {
    inner: tokio::net::TcpStream,
    traffic: Arc<Mutex<(usize, usize)>>,
}
impl AsyncRead for TracedStream {
    fn poll_read(mut self: Pin<&mut Self>, cx: &mut Context<'_>, buf: &mut ReadBuf<'_>) -> Poll<io::Result<()>> {
        let before = buf.filled().len();
        let result = Pin::new(&mut self.inner).poll_read(cx, buf);
        if let Poll::Ready(Ok(())) = &result { self.traffic.lock().unwrap().1 += buf.filled().len() - before; }
        result
    }
}
impl AsyncWrite for TracedStream {
    fn poll_write(mut self: Pin<&mut Self>, cx: &mut Context<'_>, data: &[u8]) -> Poll<io::Result<usize>> {
        match Pin::new(&mut self.inner).poll_write(cx, data) {
            Poll::Ready(Ok(n)) => { self.traffic.lock().unwrap().0 += n; Poll::Ready(Ok(n)) }
            other => other,
        }
    }
    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> { Pin::new(&mut self.inner).poll_flush(cx) }
    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> { Pin::new(&mut self.inner).poll_shutdown(cx) }
}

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

struct Server {
    child: Child,
    output: Arc<Mutex<String>>,
    error: Arc<Mutex<String>>,
    trace: std::path::PathBuf,
}
impl Server {
    fn diagnostics(&mut self) -> String {
        let trace = std::fs::read_to_string(&self.trace).unwrap_or_default();
        if let Ok(Some(status)) = self.child.try_wait() {
            return format!("OpenSSL server exited with {status}; stdout={}; stderr={}; TLS trace={trace}",
                self.output.lock().unwrap(), self.error.lock().unwrap());
        }
        let _ = self.child.kill();
        let status = self.child.wait();
        format!("OpenSSL server stdout={}; stderr={}; TLS trace={trace}; exit={:?}",
            self.output.lock().unwrap(), self.error.lock().unwrap(),
            status.ok().and_then(|status| status.code()))
    }
}
impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn start(openssl: &str, psk_hex: &str, cipher: &str) -> (Server, u16) {
    let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let trace = std::env::temp_dir().join(format!("zag-tls-{}-{port}.log", std::process::id()));
    let mut child = Command::new(openssl)
        .args(["s_server", "-tls1_2", "-nocert", "-psk", psk_hex, "-psk_identity", "", "-cipher", cipher])
        .args(["-accept", &format!("127.0.0.1:{port}"), "-naccept", "2", "-quiet", "-msgfile", trace.to_str().unwrap(), "-state"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let output = Arc::new(Mutex::new(String::new()));
    let error = Arc::new(Mutex::new(String::new()));
    let stdout = child.stdout.take().unwrap();
    let stdout_capture = output.clone();
    std::thread::spawn(move || {
        for line in BufReader::new(stdout).lines().map_while(Result::ok) {
            stdout_capture.lock().unwrap().push_str(&line);
            stdout_capture.lock().unwrap().push('\n');
        }
    });
    let stderr = child.stderr.take().unwrap();
    let stderr_capture = error.clone();
    std::thread::spawn(move || {
        for line in BufReader::new(stderr).lines().map_while(Result::ok) {
            stderr_capture.lock().unwrap().push_str(&line);
            stderr_capture.lock().unwrap().push('\n');
        }
    });
    (Server { child, output, error, trace }, port)
}

async fn connect(port: u16, psk: &[u8]) -> Result<(), String> {
    let address = std::net::SocketAddr::from(([127, 0, 0, 1], port));
    let stream = tokio::time::timeout(Duration::from_secs(3), tokio::net::TcpStream::connect(address))
        .await.map_err(|_| format!("TCP connect timed out to {address}"))?
        .map_err(|error| format!("TCP connect to {address} failed: {error}"))?;
    let traffic = Arc::new(Mutex::new((0, 0)));
    let stream = TracedStream { inner: stream, traffic: traffic.clone() };
    tokio::time::timeout(Duration::from_secs(5), idevice::remote_pairing::tls_psk::tls_psk_handshake(stream, psk))
        .await.map_err(|_| format!("TLS handshake timed out after TCP connected to {address}; client bytes written/read={:?}", traffic.lock().unwrap()))?
        .map(|_| ())
        .map_err(|error| format!("TLS handshake to {address} failed: {error:?}"))
}

fn wait_for_listener(port: u16, server: &mut Server, cipher: &str) {
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    loop {
        match std::net::TcpStream::connect(("127.0.0.1", port)) {
            Ok(probe) => { drop(probe); return; }
            Err(error) if std::time::Instant::now() < deadline => {
                std::thread::sleep(Duration::from_millis(10));
                let _ = error;
            }
            Err(error) => panic!("{cipher}: OpenSSL TCP listener did not become ready: {error}; {}", server.diagnostics()),
        }
    }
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
        wait_for_listener(port, &mut server, cipher);
        if let Err(error) = connect(port, &psk).await {
            panic!("{cipher}: {error}; {}", server.diagnostics());
        }

        let (mut server, port) = start(&openssl, &hex, cipher);
        wait_for_listener(port, &mut server, cipher);
        assert!(connect(port, &[0xa5; 32]).await.is_err(), "{cipher}: wrong PSK must fail");
        let _ = server.diagnostics();
    }
}
