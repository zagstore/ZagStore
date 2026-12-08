//! Zag Store fork: Apple's GSA edge answers only two requests per connection
//! and the third with 503 text/html. These tests check, against a local
//! HTTP/1.1 stand-in on 127.0.0.1, that the Apple client opens one
//! connection per request. They live here, outside src/, because src/ may
//! hold no plain-http URL (scripts/test-zag-isideload-fork.sh).

use isideload::auth::grandslam::single_use_connections;

/// A local HTTP/1.1 server that, like gsa.apple.com, keeps connections
/// alive but answers 503 from the third request on one connection.
fn edge_stub() -> (String, std::sync::Arc<std::sync::atomic::AtomicUsize>) {
    use std::io::{BufRead, BufReader, Write};
    use std::sync::atomic::Ordering;
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}/grandslam", listener.local_addr().unwrap());
    let connections = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let counter = connections.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { break };
            counter.fetch_add(1, Ordering::SeqCst);
            std::thread::spawn(move || {
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut writer = stream;
                for served in 1.. {
                    let mut line = String::new();
                    loop {
                        line.clear();
                        if reader.read_line(&mut line).unwrap_or(0) == 0 { return }
                        if line == "\r\n" { break }
                    }
                    let (status, kind, body) =
                        if served <= 2 { ("200 OK", "text/x-xml-plist", "<plist/>") } else { ("503 Service Unavailable", "text/html", "<html/>") };
                    let response = format!("HTTP/1.1 {status}\r\nContent-Type: {kind}\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}", body.len());
                    if writer.write_all(response.as_bytes()).is_err() { return }
                }
            });
        }
    });
    (address, connections)
}

async fn statuses(client: reqwest::Client, url: &str) -> Vec<u16> {
    let mut out = vec![];
    for _ in 0..4 {
        let response = client.get(url).send().await.unwrap();
        out.push(response.status().as_u16());
        response.bytes().await.unwrap();
    }
    out
}

#[tokio::test]
async fn every_request_gets_its_own_connection() {
    use std::sync::atomic::Ordering;
    let _ = rustls::crypto::ring::default_provider().install_default();
    // Control: a pooled client reuses the connection and hits the 503.
    let (url, connections) = edge_stub();
    assert_eq!(statuses(reqwest::Client::builder().http1_only().build().unwrap(), &url).await, [200, 200, 503, 503]);
    assert_eq!(connections.load(Ordering::SeqCst), 1);

    let (url, connections) = edge_stub();
    let client = single_use_connections(reqwest::Client::builder()).build().unwrap();
    assert_eq!(statuses(client, &url).await, [200, 200, 200, 200]);
    assert_eq!(connections.load(Ordering::SeqCst), 4);
}

#[tokio::test]
async fn trace_records_each_request_on_its_own_connection() {
    use std::sync::atomic::Ordering;
    let _ = rustls::crypto::ring::default_provider().install_default();
    let (url, connections) = edge_stub();
    let url = format!("{url}/GsService2/lookup");
    let client = reqwest_middleware::ClientBuilder::new(single_use_connections(reqwest::Client::builder()).build().unwrap())
        .with(isideload::auth::trace::Tracer)
        .build();
    isideload::auth::trace::reset();
    for _ in 0..4 {
        client.get(&url).send().await.unwrap().bytes().await.unwrap();
    }
    let trace: Vec<_> = isideload::auth::trace::entries().into_iter().filter(|e| e.operation == "lookup").collect();
    assert_eq!(connections.load(Ordering::SeqCst), 4);
    assert_eq!(trace.len(), 4);
    assert!(trace.iter().all(|e| e.status == 200 && e.protocol == "http/1.1"
        && e.content_type.as_deref() == Some("text/x-xml-plist") && e.bytes == Some(8)));
}
