//! Zag Store fork: a privacy-safe record of each request to Apple, matching
//! Zag Store's native sign-in trace. Each entry keeps only a fixed operation
//! name, the status, the response's content type, body size (Content-Length),
//! Retry-After, protocol, duration and clock offset. Never a header value
//! beyond those, a body, a query, a credential or an identifier.

use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;

use reqwest_middleware::{Middleware, Next};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TraceEntry {
    pub operation: String,
    pub status: u16,
    pub content_type: Option<String>,
    pub bytes: Option<u64>,
    pub protocol: &'static str,
    pub millis: u128,
    pub skew: Option<i64>,
    pub retry_after: Option<String>,
}

static TRACE: Mutex<Vec<TraceEntry>> = Mutex::new(Vec::new());
/// Whether a verification request was sent, so the SRP exchange repeated
/// after 2FA is named as re-authentication.
static VERIFICATION_SENT: AtomicBool = AtomicBool::new(false);

/// Zag Store fork, Windows diagnostics: the last GrandSlam rejection.
/// Apple's message (`em`) without control characters and at most 400
/// characters, and the names and plist types of the Status and response
/// fields (never their values). The desktop relay prints it only on Windows;
/// the consumer sanitises and redacts the message again.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Rejection {
    pub code: i64,
    pub operation: Option<String>,
    pub message: Option<String>,
    pub status_fields: Vec<(String, &'static str)>,
    pub response_fields: Vec<(String, &'static str)>,
}

static REJECTION: Mutex<Option<Rejection>> = Mutex::new(None);

fn plist_type(value: &plist::Value) -> &'static str {
    match value {
        plist::Value::Dictionary(_) => "dict",
        plist::Value::Array(_) => "array",
        plist::Value::Data(_) => "data",
        plist::Value::String(_) => "string",
        plist::Value::Integer(_) => "integer",
        plist::Value::Boolean(_) => "boolean",
        plist::Value::Real(_) => "real",
        plist::Value::Date(_) => "date",
        _ => "other",
    }
}

fn field_shape(fields: &plist::Dictionary) -> Vec<(String, &'static str)> {
    fields
        .iter()
        .take(32)
        .map(|(name, value)| {
            let safe = name.len() <= 40 && !name.is_empty()
                && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_');
            (if safe { name.clone() } else { "?".into() }, plist_type(value))
        })
        .collect()
}

/// The shape of a rejected GrandSlam response, attributed to the last request.
pub fn rejection_shape(response: &plist::Dictionary, status: &plist::Dictionary, code: i64) -> Rejection {
    let message = status.get("em").and_then(|v| v.as_string()).map(|text| {
        text.chars().filter(|c| !c.is_control()).take(400).collect::<String>()
    }).filter(|text| !text.trim().is_empty());
    Rejection {
        code,
        operation: entries().last().map(|e| e.operation.clone()),
        message,
        status_fields: field_shape(status),
        response_fields: field_shape(response),
    }
}

pub fn record_rejection(rejection: Rejection) {
    *REJECTION.lock().unwrap_or_else(|e| e.into_inner()) = Some(rejection);
}

pub fn rejection() -> Option<Rejection> {
    REJECTION.lock().unwrap_or_else(|e| e.into_inner()).clone()
}

/// Starts a new trace for one sign-in.
pub fn reset() {
    TRACE.lock().unwrap_or_else(|e| e.into_inner()).clear();
    *REJECTION.lock().unwrap_or_else(|e| e.into_inner()) = None;
    VERIFICATION_SENT.store(false, Ordering::SeqCst);
}

pub fn entries() -> Vec<TraceEntry> {
    TRACE.lock().unwrap_or_else(|e| e.into_inner()).clone()
}

/// A fixed name for a request from its path, method, whether it carries a
/// code header and, for GsService2, the plist operation `o`. The same names
/// as Zag Store's `ZagAppleAuthTransport.operation`.
pub fn operation(host: &str, method: &str, path: &str, body: Option<&[u8]>, has_code: bool, after_verification: bool) -> String {
    if host == "developerservices2.apple.com" {
        return "developer-services".into();
    }
    if host != "gsa.apple.com" {
        return "anisette-provider".into();
    }
    let path = path.to_ascii_lowercase();
    if path.ends_with("/grandslam/gsservice2/lookup") {
        return "lookup".into();
    }
    if path.ends_with("/grandslam/gsservice2") && method == "POST" {
        let o = body
            .and_then(|b| plist::from_bytes::<plist::Dictionary>(b).ok())
            .and_then(|d| d.get("Request").and_then(|r| r.as_dictionary()).cloned())
            .and_then(|r| r.get("o").and_then(|o| o.as_string()).map(str::to_string));
        return match (o.as_deref(), after_verification) {
            (Some("init"), false) => "srp-init",
            (Some("init"), true) => "reauth-srp-init",
            (Some("complete"), false) => "srp-complete",
            (Some("complete"), true) => "reauth-srp-complete",
            (Some("apptokens"), _) => "apptokens",
            _ => "gsservice",
        }
        .into();
    }
    if path.contains("startmachineprovisioning") || path.contains("startprovisioning") {
        return "start-provisioning".into();
    }
    if path.contains("finishmachineprovisioning") || path.contains("finishprovisioning") {
        return "finish-provisioning".into();
    }
    if path.contains("securitycode") || has_code {
        return "code-submission".into();
    }
    if path.ends_with("/verify/phone") && method == "PUT" {
        return "sms-delivery".into();
    }
    "verification-request".into()
}

/// A header value cut to a short, plain form; anything else is dropped.
fn sanitize(value: Option<&http::HeaderValue>, limit: usize) -> Option<String> {
    let text = value?.to_str().ok()?.split(';').next()?.trim();
    let plain = !text.is_empty()
        && text.len() <= limit
        && text.chars().all(|c| c.is_ascii_alphanumeric() || " ,:/+.-".contains(c));
    plain.then(|| text.to_string())
}

/// "lookup 200 (text/x-xml-plist, 30482 B, http/1.1, 858 ms, skew -1s) > …"
pub fn summary(trace: &[TraceEntry]) -> String {
    trace
        .iter()
        .map(|e| {
            let mut meta = Vec::new();
            if let Some(t) = &e.content_type {
                meta.push(t.clone());
            }
            if let Some(r) = &e.retry_after {
                meta.push(format!("retry-after {r}"));
            }
            if let Some(b) = e.bytes {
                meta.push(format!("{b} B"));
            }
            meta.push(e.protocol.to_string());
            meta.push(format!("{} ms", e.millis));
            if let Some(s) = e.skew {
                meta.push(format!("skew {}{s}s", if s >= 0 { "+" } else { "" }));
            }
            format!("{} {} ({})", e.operation, e.status, meta.join(", "))
        })
        .collect::<Vec<_>>()
        .join(" > ")
}

/// The last request's Retry-After, when Apple sent one.
pub fn retry_after() -> Option<String> {
    entries().last().and_then(|e| e.retry_after.clone())
}

/// Records each request that receives a response. Runs inside the Guard, so
/// only allowed requests are seen; it changes nothing about the request.
pub struct Tracer;

#[async_trait::async_trait]
impl Middleware for Tracer {
    async fn handle(
        &self,
        req: reqwest::Request,
        extensions: &mut http::Extensions,
        next: Next<'_>,
    ) -> reqwest_middleware::Result<reqwest::Response> {
        let host = req.url().host_str().unwrap_or("").to_string();
        let has_code = req.headers().keys().any(|k| k.as_str().eq_ignore_ascii_case("security-code"));
        let op = operation(
            &host,
            req.method().as_str(),
            req.url().path(),
            req.body().and_then(|b| b.as_bytes()),
            has_code,
            VERIFICATION_SENT.load(Ordering::SeqCst),
        );
        if matches!(op.as_str(), "verification-request" | "sms-delivery" | "code-submission") {
            VERIFICATION_SENT.store(true, Ordering::SeqCst);
        }
        let started = Instant::now();
        let response = next.run(req, extensions).await?;
        let headers = response.headers();
        let skew = headers
            .get(http::header::DATE)
            .and_then(|d| d.to_str().ok())
            .and_then(crate::net_policy::observe::parse_http_date)
            .map(|server| server - crate::net_policy::time_gate::device_now());
        let entry = TraceEntry {
            operation: op,
            status: response.status().as_u16(),
            content_type: sanitize(headers.get(http::header::CONTENT_TYPE), 40),
            bytes: response.content_length(),
            protocol: match response.version() {
                http::Version::HTTP_2 => "h2",
                http::Version::HTTP_11 => "http/1.1",
                _ => "other",
            },
            millis: started.elapsed().as_millis(),
            skew,
            retry_after: sanitize(headers.get(http::header::RETRY_AFTER), 40),
        };
        TRACE.lock().unwrap_or_else(|e| e.into_inner()).push(entry);
        Ok(response)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn srp(o: &str) -> Vec<u8> {
        let mut request = plist::Dictionary::new();
        request.insert("o".into(), o.into());
        request.insert("u".into(), "redacted".into());
        let mut top = plist::Dictionary::new();
        top.insert("Request".into(), request.into());
        let mut out = Vec::new();
        plist::to_writer_xml(&mut out, &top).unwrap();
        out
    }

    #[test]
    fn remote_provider_requests_are_not_verification() {
        assert_eq!(
            operation(
                "provider.example",
                "GET",
                "/v3/client_info",
                None,
                false,
                false
            ),
            "anisette-provider"
        );

        assert_eq!(
            operation(
                "provider.example",
                "POST",
                "/v3/get_headers",
                None,
                false,
                false
            ),
            "anisette-provider"
        );
    }

    #[test]
    fn operations_match_zag_store() {
        let gs = "/grandslam/GsService2";
        let names: Vec<String> = [
            ("GET", "/grandslam/GsService2/lookup", None, false, false),
            ("POST", gs, Some(srp("init")), false, false),
            ("POST", gs, Some(srp("complete")), false, false),
            ("GET", "/auth/verify/trusteddevice", None, false, false),
            ("GET", "/grandslam/GsService2/validate", None, true, true),
            ("POST", gs, Some(srp("init")), false, true),
            ("POST", gs, Some(srp("complete")), false, true),
            ("POST", gs, Some(srp("apptokens")), false, true),
            ("PUT", "/auth/verify/phone", None, false, false),
            ("POST", "/grandslam/MidService/finishMachineProvisioning", None, false, false),
        ]
        .into_iter()
        .map(|(m, p, b, code, after)| operation("gsa.apple.com", m, p, b.as_deref(), code, after))
        .collect();
        assert_eq!(names, ["lookup", "srp-init", "srp-complete", "verification-request", "code-submission",
            "reauth-srp-init", "reauth-srp-complete", "apptokens", "sms-delivery", "finish-provisioning"]);
        assert!(!names.concat().contains("redacted"));
        assert_eq!(operation("developerservices2.apple.com", "POST", "/services/QH65B2/listTeams.action", None, false, false),
            "developer-services");
    }

    #[test]
    fn summary_reports_only_sanitized_facts() {
        let entry = TraceEntry {
            operation: "reauth-srp-complete".into(),
            status: 503,
            content_type: sanitize(Some(&http::HeaderValue::from_static("text/html; charset=utf-8")), 40),
            bytes: Some(190),
            protocol: "http/1.1",
            millis: 55,
            skew: Some(-1),
            retry_after: sanitize(Some(&http::HeaderValue::from_static("120")), 40),
        };
        assert_eq!(summary(&[entry]), "reauth-srp-complete 503 (text/html, retry-after 120, 190 B, http/1.1, 55 ms, skew -1s)");
        assert_eq!(sanitize(Some(&http::HeaderValue::from_static("x\"<script>")), 40), None);
    }

    #[test]
    fn rejection_keeps_only_names_types_and_a_bounded_message() {
        let mut status = plist::Dictionary::new();
        status.insert("ec".into(), plist::Value::Integer((-20970i64).into()));
        status.insert("em".into(), plist::Value::String(format!("Bad\u{7}{}", "x".repeat(500))));
        status.insert("bad key!".into(), plist::Value::String("secret".into()));
        let mut response = plist::Dictionary::new();
        response.insert("Status".into(), plist::Value::Dictionary(status.clone()));
        response.insert("B".into(), plist::Value::Data(vec![1, 2, 3]));
        let shape = rejection_shape(&response, &status, -20970);
        assert_eq!(shape.code, -20970);
        let message = shape.message.clone().unwrap();
        assert!(message.starts_with("Badx") && message.chars().count() == 400);
        assert!(shape.status_fields.contains(&("ec".into(), "integer")));
        assert!(shape.status_fields.contains(&("?".into(), "string")));
        assert!(shape.response_fields.contains(&("B".into(), "data")));
        let printed = format!("{:?}", shape);
        assert!(!printed.contains("secret"));
    }
}
