//! Bounded, structured JSON diagnostics.
//!
//! Every string that came from a device or the network is truncated, lists are
//! capped, and the report records how much was left out.

use std::time::Instant;

use serde_json::{json, Map, Value};

use crate::Failure;

pub const SCHEMA: &str = "zag-tvos-diagnostics/1";
pub const MAX_MESSAGE: usize = 300;
pub const MAX_FIELD: usize = 128;
pub const MAX_APPS: usize = 500;
pub const MAX_DEVICES: usize = 32;

pub fn truncate(text: &mut String, max: usize) {
    if text.len() > max {
        let mut end = max;
        while !text.is_char_boundary(end) {
            end -= 1;
        }
        text.truncate(end);
        text.push('…');
    }
}

/// A device-supplied string, cleaned of control characters and truncated.
pub fn field(value: &str) -> String {
    let mut text: String = value.chars().filter(|c| !c.is_control()).collect();
    truncate(&mut text, MAX_FIELD);
    text
}

pub struct Report {
    operation: &'static str,
    started: Instant,
    stages: Vec<Value>,
    data: Map<String, Value>,
}

impl Report {
    pub fn new(operation: &'static str) -> Self {
        Self { operation, started: Instant::now(), stages: Vec::new(), data: Map::new() }
    }

    /// Runs one stage and records its outcome and duration.
    pub async fn stage<T>(
        &mut self,
        name: &'static str,
        future: impl std::future::Future<Output = Result<T, Failure>>,
    ) -> Result<T, Failure> {
        let start = Instant::now();
        let result = future.await;
        let mut entry = json!({"stage": name, "ok": result.is_ok(), "ms": start.elapsed().as_millis() as u64});
        if let Err(failure) = &result {
            entry["code"] = json!(failure.code);
        }
        self.stages.push(entry);
        result
    }

    pub fn set(&mut self, key: &str, value: Value) {
        self.data.insert(key.to_owned(), value);
    }

    pub fn finish(self, outcome: Result<(), Failure>) -> Value {
        let mut report = json!({
            "schema": SCHEMA,
            "operation": self.operation,
            "ok": outcome.is_ok(),
            "elapsed_ms": self.started.elapsed().as_millis() as u64,
            "stages": self.stages,
        });
        for (key, value) in self.data {
            report[key] = value;
        }
        if let Err(failure) = outcome {
            report["error"] = json!({"code": failure.code, "message": failure.message});
        }
        report
    }
}

/// Summarises an Installation Proxy lookup: sorted, capped, fields truncated.
pub fn inventory(apps: &std::collections::HashMap<String, plist::Value>) -> Value {
    let text = |dict: Option<&plist::Dictionary>, key: &str| {
        dict.and_then(|d| d.get(key)).and_then(plist::Value::as_string).map(field)
    };
    let mut ids: Vec<&String> = apps.keys().collect();
    ids.sort();
    let mut by_type: Map<String, Value> = Map::new();
    for app in apps.values() {
        let kind = text(app.as_dictionary(), "ApplicationType").unwrap_or_else(|| "Unknown".into());
        let count = by_type.get(&kind).and_then(Value::as_u64).unwrap_or(0) + 1;
        by_type.insert(kind, json!(count));
    }
    let listed: Vec<Value> = ids
        .iter()
        .take(MAX_APPS)
        .map(|id| {
            let dict = apps[*id].as_dictionary();
            json!({
                "bundle_id": field(id),
                "name": text(dict, "CFBundleDisplayName").or_else(|| text(dict, "CFBundleName")),
                "version": text(dict, "CFBundleShortVersionString"),
                "build": text(dict, "CFBundleVersion"),
                "type": text(dict, "ApplicationType"),
            })
        })
        .collect();
    json!({
        "count": apps.len(),
        "by_type": by_type,
        "listed": listed.len(),
        "truncated": apps.len() > MAX_APPS,
        "apps": listed,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strings_are_cleaned_and_bounded() {
        let long = "é".repeat(400);
        assert!(field(&long).len() <= MAX_FIELD + '…'.len_utf8());
        assert_eq!(field("Apple\u{0}TV\n"), "AppleTV");
        let failure = Failure::new("x", "m".repeat(5000));
        assert!(failure.message.len() <= MAX_MESSAGE + 3);
    }

    #[test]
    fn inventory_is_capped_and_sorted() {
        let mut apps = std::collections::HashMap::new();
        for i in 0..(MAX_APPS + 20) {
            let mut d = plist::Dictionary::new();
            d.insert("ApplicationType".into(), plist::Value::String(if i % 2 == 0 { "User" } else { "System" }.into()));
            d.insert("CFBundleName".into(), plist::Value::String("n".repeat(1000)));
            apps.insert(format!("com.example.{i:04}"), plist::Value::Dictionary(d));
        }
        apps.insert("com.example.odd".into(), plist::Value::String("not a dictionary".into()));
        let summary = inventory(&apps);
        assert_eq!(summary["count"], json!(MAX_APPS + 21));
        assert_eq!(summary["truncated"], json!(true));
        assert_eq!(summary["apps"].as_array().unwrap().len(), MAX_APPS);
        assert_eq!(summary["apps"][0]["bundle_id"], json!("com.example.0000"));
        assert!(summary["apps"][0]["name"].as_str().unwrap().len() <= MAX_FIELD + 3);
        assert_eq!(summary["by_type"]["Unknown"], json!(1));
    }

    #[test]
    fn failed_reports_carry_code_and_stage() {
        let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        let mut report = Report::new("inspect");
        let _ = runtime.block_on(report.stage("rsd", async { Err::<(), _>(Failure::timeout("RSD")) }));
        let value = report.finish(Err(Failure::timeout("RSD")));
        assert_eq!(value["ok"], json!(false));
        assert_eq!(value["stages"][0]["code"], json!("timeout"));
        assert_eq!(value["error"]["code"], json!("timeout"));
    }
}
