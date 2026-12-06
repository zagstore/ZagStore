//! Privacy-safe wire diagnostics for the RemotePairing control connection.
//!
//! `Wire` wraps the socket and re-parses the `RPPairing` frames passing through
//! it. Only envelope metadata is kept: direction, frame length, sequence number,
//! `originatedBy`, the protocol key path (e.g. `plain/event/pairingData`), the
//! pairing kind, the TLV state number, and socket outcomes (EOF, reset, ...).
//! Payload values, PINs, keys, proofs and identifiers are never recorded.

use std::io;
use std::pin::Pin;
use std::sync::{Arc, Mutex};
use std::task::{Context, Poll};
use std::time::Instant;

use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
use serde_json::{json, Map, Value};
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};

const MAGIC: &[u8] = b"RPPairing";
const MAX_ENTRIES: usize = 64;
const KINDS: [&str; 2] = ["setupManualPairing", "verifyManualPairing"];
/// Message labels that may appear in diagnostics; anything else is `other`.
const LABELS: [&str; 13] = [
    "plain", "streamEncrypted", "request", "response", "event", "handshake", "pairingData",
    "pairVerifyFailed", "awaitingUserConsent", "pairingRejectedWithError", "createListener",
    "createRemoteUnlockKey", "peerDeviceInfo",
];

#[derive(Debug)]
pub struct WireLog {
    started: Instant,
    entries: Vec<Value>,
    dropped: usize,
    sent: Vec<u8>,
    received: Vec<u8>,
    /// Set when the peer sent bytes that are not an RPPairing frame.
    pub bad_frame: bool,
    /// Last socket outcome seen on the read side.
    pub outcome: Option<&'static str>,
}

pub type SharedLog = Arc<Mutex<WireLog>>;

pub fn new_log() -> SharedLog {
    Arc::new(Mutex::new(WireLog {
        started: Instant::now(),
        entries: Vec::new(),
        dropped: 0,
        sent: Vec::new(),
        received: Vec::new(),
        bad_frame: false,
        outcome: None,
    }))
}

impl WireLog {
    fn push(&mut self, mut entry: Value) {
        if self.entries.len() >= MAX_ENTRIES {
            self.dropped += 1;
            return;
        }
        entry["t_ms"] = json!(self.started.elapsed().as_millis() as u64);
        self.entries.push(entry);
    }

    pub fn snapshot(&self) -> Value {
        json!({"frames": self.entries, "dropped": self.dropped})
    }

    /// Host sequence numbers seen in sent frames, in order.
    pub fn sequences(&self, direction: &str) -> Vec<u64> {
        self.entries
            .iter()
            .filter(|e| e["dir"] == direction)
            .filter_map(|e| e["seq"].as_u64())
            .collect()
    }

    pub fn entries(&self) -> &[Value] {
        &self.entries
    }

    fn feed(&mut self, direction: &'static str, bytes: &[u8]) {
        let mut buffer = std::mem::take(if direction == "send" { &mut self.sent } else { &mut self.received });
        buffer.extend_from_slice(bytes);
        while buffer.len() >= MAGIC.len() + 2 {
            if &buffer[..MAGIC.len()] != MAGIC {
                self.push(json!({"dir": direction, "event": "bad_magic", "bytes": buffer.len()}));
                if direction == "recv" {
                    self.bad_frame = true;
                }
                buffer.clear();
                break;
            }
            let len = u16::from_be_bytes([buffer[MAGIC.len()], buffer[MAGIC.len() + 1]]) as usize;
            let total = MAGIC.len() + 2 + len;
            if buffer.len() < total {
                break;
            }
            let mut entry = describe(&buffer[MAGIC.len() + 2..total]);
            entry["dir"] = json!(direction);
            entry["bytes"] = json!(total);
            if entry["event"] == "malformed_json" && direction == "recv" {
                self.bad_frame = true;
            }
            self.push(entry);
            buffer.drain(..total);
        }
        *(if direction == "send" { &mut self.sent } else { &mut self.received }) = buffer;
    }

    fn socket(&mut self, direction: &'static str, outcome: &'static str) {
        if direction == "recv" {
            self.outcome = Some(outcome);
        }
        let pending = if direction == "recv" { self.received.len() } else { self.sent.len() };
        self.push(json!({"dir": direction, "event": outcome, "partial_bytes": pending}));
    }
}

/// Envelope metadata of one frame body. Values are never copied, except the
/// sequence number, the `originatedBy` role, allow-listed pairing kinds,
/// booleans of `startNewSession`, and the TLV state byte.
fn describe(body: &[u8]) -> Value {
    let Ok(value) = serde_json::from_slice::<Value>(body) else {
        return json!({"event": "malformed_json"});
    };
    let mut entry = Map::new();
    entry.insert("event".into(), json!("frame"));
    if let Some(seq) = value["sequenceNumber"].as_u64() {
        entry.insert("seq".into(), json!(seq));
    }
    if let Some(origin) = value["originatedBy"].as_str().filter(|o| ["host", "device"].contains(o)) {
        entry.insert("origin".into(), json!(origin));
    }
    // Walk single-key dictionaries and the `_0`/`_1` wrappers to name the message.
    let mut path = Vec::new();
    let mut node = &value["message"];
    for _ in 0..8 {
        let Some(object) = node.as_object().filter(|o| o.len() == 1) else { break };
        let Some((key, next)) = object.iter().next() else { break };
        if key != "_0" && key != "_1" {
            path.push(if LABELS.contains(&key.as_str()) { key.as_str() } else { "other" });
        }
        if key == "pairingData" || key == "streamEncrypted" {
            node = next;
            break;
        }
        node = next;
    }
    entry.insert("type".into(), json!(path.join("/")));
    let pairing = node.get("_0").unwrap_or(node);
    if let Some(kind) = pairing.get("kind").and_then(Value::as_str).filter(|k| KINDS.contains(k)) {
        entry.insert("kind".into(), json!(kind));
    }
    if let Some(new_session) = pairing.get("startNewSession").and_then(Value::as_bool) {
        entry.insert("startNewSession".into(), json!(new_session));
    }
    if pairing.get("sendingHost").is_some() {
        entry.insert("sendingHost".into(), json!(true));
    }
    if let Some(data) = pairing.get("data").and_then(Value::as_str).and_then(|d| B64.decode(d).ok()) {
        if let Ok(items) = crate::tlv::decode(&data) {
            if let Some(state) = crate::tlv::find(&items, crate::tlv::STATE).and_then(|s| s.first()) {
                entry.insert("state".into(), json!(state));
            }
            if crate::tlv::find(&items, crate::tlv::ERROR).is_some() {
                entry.insert("tlv_error".into(), json!(true));
            }
        }
    }
    Value::Object(entry)
}

fn outcome(kind: io::ErrorKind) -> &'static str {
    use io::ErrorKind::*;
    match kind {
        UnexpectedEof => "eof",
        ConnectionReset | ConnectionAborted => "reset",
        BrokenPipe => "broken_pipe",
        TimedOut => "timeout",
        _ => "io_error",
    }
}

#[derive(Debug)]
pub struct Wire<S> {
    inner: S,
    log: SharedLog,
}

impl<S> Wire<S> {
    pub fn new(inner: S, log: SharedLog) -> Self {
        Self { inner, log }
    }
}

impl<S: AsyncRead + Unpin> AsyncRead for Wire<S> {
    fn poll_read(mut self: Pin<&mut Self>, cx: &mut Context<'_>, buf: &mut ReadBuf<'_>) -> Poll<io::Result<()>> {
        let before = buf.filled().len();
        let result = Pin::new(&mut self.inner).poll_read(cx, buf);
        let mut log = self.log.lock().expect("wire log");
        match &result {
            Poll::Ready(Ok(())) if buf.filled().len() == before && buf.remaining() > 0 => log.socket("recv", "eof"),
            Poll::Ready(Ok(())) => log.feed("recv", &buf.filled()[before..]),
            Poll::Ready(Err(e)) => log.socket("recv", outcome(e.kind())),
            Poll::Pending => {}
        }
        result
    }
}

impl<S: AsyncWrite + Unpin> AsyncWrite for Wire<S> {
    fn poll_write(mut self: Pin<&mut Self>, cx: &mut Context<'_>, data: &[u8]) -> Poll<io::Result<usize>> {
        let result = Pin::new(&mut self.inner).poll_write(cx, data);
        let mut log = self.log.lock().expect("wire log");
        match &result {
            Poll::Ready(Ok(n)) => log.feed("send", &data[..*n]),
            Poll::Ready(Err(e)) => log.socket("send", outcome(e.kind())),
            Poll::Pending => {}
        }
        result
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.inner).poll_flush(cx)
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.inner).poll_shutdown(cx)
    }
}

/// Maps a dependency error to a stable failure code, distinguishing peer EOF,
/// reset, timeout and malformed frames.
pub fn classify(stage: &str, error: &idevice::IdeviceError, log: &SharedLog) -> crate::Failure {
    use crate::Failure;
    if log.lock().map(|l| l.bad_frame).unwrap_or(false) {
        return Failure::new("malformed_frame", format!("{stage}: the Apple TV sent a frame that is not RemotePairing"));
    }
    match error {
        idevice::IdeviceError::Socket(e) => match outcome(e.kind()) {
            "eof" => Failure::new("peer_closed", format!("{stage}: the Apple TV closed the connection")),
            "reset" | "broken_pipe" => Failure::new("connection_reset", format!("{stage}: the connection was reset")),
            "timeout" => Failure::timeout(stage),
            _ => Failure::new("transport_error", format!("{stage}: socket error ({:?})", e.kind())),
        },
        idevice::IdeviceError::Json(_) => Failure::malformed(format!("{stage}: message is not valid JSON")),
        other => Failure::transport(stage, other),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(value: Value) -> Vec<u8> {
        let body = serde_json::to_vec(&value).unwrap();
        [MAGIC, &(body.len() as u16).to_be_bytes(), &body].concat()
    }

    #[test]
    fn frames_are_described_without_payloads() {
        let log = new_log();
        let data = B64.encode(crate::tlv::encode(&[(crate::tlv::STATE, &[1]), (crate::tlv::PUBLIC_KEY, &[0xAB; 32])]));
        let bytes = frame(json!({
            "message": {"plain": {"_0": {"event": {"_0": {"pairingData": {"_0": {
                "data": data, "kind": "verifyManualPairing", "startNewSession": true, "sendingHost": "Secret Mac"
            }}}}}}},
            "originatedBy": "host", "sequenceNumber": 3
        }));
        // Split delivery is reassembled.
        let mut l = log.lock().unwrap();
        l.feed("send", &bytes[..5]);
        l.feed("send", &bytes[5..]);
        let entry = &l.entries()[0];
        assert_eq!(entry["seq"], json!(3));
        assert_eq!(entry["origin"], json!("host"));
        assert_eq!(entry["type"], json!("plain/event/pairingData"));
        assert_eq!(entry["kind"], json!("verifyManualPairing"));
        assert_eq!(entry["state"], json!(1));
        assert_eq!(entry["bytes"], json!(bytes.len()));
        let text = l.snapshot().to_string();
        assert!(!text.contains(&data) && !text.contains("Secret Mac") && !text.contains("q6ur"));
    }

    #[test]
    fn unknown_labels_are_not_echoed() {
        let log = new_log();
        let bytes = frame(json!({"message": {"plain": {"_0": {"event": {"_0": {"hostname-leak": {}}}}}}, "sequenceNumber": 0}));
        log.lock().unwrap().feed("recv", &bytes);
        let entry = log.lock().unwrap().snapshot();
        assert_eq!(entry["frames"][0]["type"], json!("plain/event/other"));
        assert!(!entry.to_string().contains("hostname-leak"));
    }

    #[test]
    fn bad_frames_and_socket_outcomes_are_recorded() {
        let log = new_log();
        log.lock().unwrap().feed("recv", b"HTTP/1.1 400 Bad Request\r\n");
        assert!(log.lock().unwrap().bad_frame);
        let eof = idevice::IdeviceError::Socket(io::Error::from(io::ErrorKind::UnexpectedEof));
        assert_eq!(classify("x", &eof, &log).code, "malformed_frame");

        let log = new_log();
        assert_eq!(classify("x", &eof, &log).code, "peer_closed");
        let reset = idevice::IdeviceError::Socket(io::Error::from(io::ErrorKind::ConnectionReset));
        assert_eq!(classify("x", &reset, &log).code, "connection_reset");
        let timeout = idevice::IdeviceError::Socket(io::Error::from(io::ErrorKind::TimedOut));
        assert_eq!(classify("x", &timeout, &log).code, "timeout");
        log.lock().unwrap().feed("recv", &frame(json!({"message": {"plain": {"_0": {}}}}))[..11]);
        log.lock().unwrap().socket("recv", "eof");
        let entries = log.lock().unwrap().snapshot();
        assert_eq!(entries["frames"][0]["event"], json!("eof"));
        assert_eq!(entries["frames"][0]["partial_bytes"], json!(11));
    }
}
