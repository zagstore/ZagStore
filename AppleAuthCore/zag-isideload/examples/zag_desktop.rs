//! Desktop transport for the installer. JSON Lines over private parent/child pipes.
use std::{
    collections::HashMap,
    io::{self, Write},
    sync::Arc,
    time::SystemTime,
};

use base64::prelude::*;
use isideload::{
    anisette::{
        AnisetteClientInfo, AnisetteData, AnisetteDataResponse, AnisetteProvider,
        remote_v3::RemoteV3AnisetteProvider,
    },
    auth::apple_account::{AppToken, AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse},
    auth::grandslam::GrandSlam,
    dev::{
        app_ids::AppIdsApi,
        app_groups::AppGroupsApi,
        certificates::CertificatesApi,
        developer_session::DeveloperSession,
        device_type::{
            DeveloperDeviceType::{self, Any, Ios, Tvos},
            dev_url,
        },
        devices::DevicesApi,
    },
    net_policy,
    util::{plist::PlistDataExtract, storage::SideloadingStorage},
};
use plist::{Dictionary, Value as Plist};
use plist_macro::plist;
use rootcause::prelude::*;
use serde::Deserialize;
use serde_json::{Value, json};
use zeroize::Zeroizing;

fn relay(event: Value) -> Result<Value, Report> {
    let mut output = io::stdout().lock();
    writeln!(output, "{event}")?;
    output.flush()?;
    let mut line = Zeroizing::new(String::new());
    io::stdin().read_line(&mut line)?;
    serde_json::from_str(&line).map_err(|_| report!("Invalid or cancelled installer response"))
}

fn field<'a>(value: &'a Value, key: &str) -> Result<&'a str, Report> {
    value[key]
        .as_str()
        .filter(|s| !s.is_empty())
        .ok_or_else(|| report!("Missing installer field"))
}

/// Reports the post-verification continuation to the installer. Phases, HTTP
/// status and the wait only. After the wait the installer must answer `true`,
/// or the sign-in stops before its next request (cancelled or gone).
struct ContinuationRelay;
impl isideload::auth::continuation::Observer for ContinuationRelay {
    fn event(&self, event: &isideload::auth::continuation::Event) -> Result<(), Report> {
        use isideload::auth::continuation::Event::*;
        let message = match *event {
            Scheduled { status, delay, retry_after } =>
                json!({"event":"auth_continuation","phase":"scheduled","status":status,"delay":delay,"retry_after":retry_after}),
            Declined { status, retry_after } =>
                json!({"event":"auth_continuation","phase":"declined","status":status,"retry_after":retry_after}),
            Resuming => json!({"event":"auth_continuation","phase":"resuming"}),
            Outcome { outcome, status } =>
                json!({"event":"auth_continuation","phase":"outcome","outcome":outcome,"status":status}),
        };
        if relay(message)? != true {
            bail!("Sign-in cancelled");
        }
        Ok(())
    }
}

/// Reports the bounded developer-access retry (auth::service_retry) to the
/// installer and performs its wait. Operation, HTTP status and the wait only.
/// During the wait the installer is asked once a second; if it is gone or
/// cancelled, the engine stops at once and the request is not repeated.
struct RetryRelay;
#[async_trait::async_trait]
impl isideload::auth::service_retry::Pacer for RetryRelay {
    fn observe(&mut self, event: &isideload::auth::service_retry::Event) -> Result<(), Report> {
        use isideload::auth::service_retry::Event::*;
        let message = match *event {
            Scheduled { operation, status, delay, retry_after } =>
                json!({"event":"service_retry","phase":"scheduled","operation":operation.name(),"status":status,"delay":delay,"retry_after":retry_after}),
            Declined { operation, status, retry_after } =>
                json!({"event":"service_retry","phase":"declined","operation":operation.name(),"status":status,"retry_after":retry_after}),
            Resuming { operation } => json!({"event":"service_retry","phase":"resuming","operation":operation.name()}),
            Outcome { operation, outcome, status } =>
                json!({"event":"service_retry","phase":"outcome","operation":operation.name(),"outcome":outcome,"status":status}),
        };
        if relay(message)? != true {
            bail!("Sign-in cancelled");
        }
        Ok(())
    }

    async fn wait(&mut self, operation: isideload::auth::service_retry::Operation, delay: std::time::Duration) -> Result<(), Report> {
        let mut remaining = delay.as_secs();
        while remaining > 0 {
            tokio::time::sleep(std::time::Duration::from_secs(1)).await;
            remaining -= 1;
            if relay(json!({"event":"service_retry","phase":"waiting","operation":operation.name(),"remaining":remaining}))? != true {
                bail!("Sign-in cancelled");
            }
        }
        Ok(())
    }
}

/// The read-only team list, for one bounded retry.
struct TeamList<'a>(&'a mut DeveloperSession);
#[async_trait::async_trait]
impl isideload::auth::service_retry::Step for TeamList<'_> {
    type Output = Dictionary;
    async fn attempt(&mut self) -> Result<Dictionary, Report> {
        self.0.send_dev_request_no_response(&dev_url("listTeams", Any), None).await
    }
}

/// The Xcode developer token for the signed-in account, for one bounded retry.
struct XcodeToken<'a>(&'a mut AppleAccount);
#[async_trait::async_trait]
impl isideload::auth::service_retry::Step for XcodeToken<'_> {
    type Output = AppToken;
    async fn attempt(&mut self) -> Result<AppToken, Report> {
        self.0.get_app_token("xcode.auth").await
    }
}

struct AnisetteStorage;
impl SideloadingStorage for AnisetteStorage {
    fn store(&self, key: &str, value: &str) -> Result<(), Report> {
        if relay(json!({"event":"state_write", "key":key, "value":value}))? != true {
            bail!("Could not store anisette state");
        }
        Ok(())
    }

    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> {
        let value = relay(json!({"event":"state_read", "key":key}))?;
        if value.is_null() {
            return Ok(None);
        }
        Ok(Some(
            value
                .as_str()
                .ok_or_else(|| report!("Invalid anisette state"))?
                .into(),
        ))
    }
}

struct NativeAnisette {
    identity: AnisetteClientInfo,
}

impl NativeAnisette {
    fn new() -> Result<Self, Report> {
        let identity = relay(json!({"event":"native_identity"}))?;
        Ok(Self {
            identity: AnisetteClientInfo {
                client_info: field(&identity, "X-MMe-Client-Info")?.to_string(),
                user_agent: field(&identity, "User-Agent")?.to_string(),
            },
        })
    }

    fn read(&self, prepare: bool) -> Result<AnisetteDataResponse, Report> {
        let headers: HashMap<String, String> =
            serde_json::from_value(relay(json!({"event":"native_headers","prepare":prepare}))?)
                .map_err(|_| report!("Invalid local anisette headers"))?;
        for (name, expected) in [
            ("X-MMe-Client-Info", &self.identity.client_info),
            ("User-Agent", &self.identity.user_agent),
        ] {
            if !headers
                .iter()
                .any(|(key, value)| key.eq_ignore_ascii_case(name) && value == expected)
            {
                bail!("Local anisette identity changed");
            }
        }
        Ok(AnisetteDataResponse::Data(
            AnisetteData::from_local_headers(&headers)?,
        ))
    }
}

#[async_trait::async_trait]
impl AnisetteProvider for NativeAnisette {
    async fn get_anisette_data(&self) -> Result<AnisetteDataResponse, Report> {
        self.read(false)
    }

    async fn resync(&self, _: &str) -> Result<AnisetteDataResponse, Report> {
        // The native ADI bridge has no resync API yet. Never reset an identity
        // or silently switch providers on an authentication failure.
        bail!(isideload::AuthProtocolError::ResynchronisationRequired)
    }

    async fn get_client_info(&self) -> Result<AnisetteClientInfo, Report> {
        Ok(self.identity.clone())
    }

    async fn provision(&mut self, _: &Arc<GrandSlam>, _: bool) -> Result<(), Report> {
        bail!("Local anisette must be prepared before sign-in")
    }
}

async fn two_factor(params: TwoFactorCallbackParams) -> Result<TwoFactorCallbackResponse, Report> {
    use TwoFactorCallbackResponse::*;
    let numbers: Vec<_> = params
        .numbers
        .iter()
        .map(|n| {
            json!({
                "id": n.id, "last_two": n.last_two_digits,
            })
        })
        .collect();
    // Report only fixed delivery states, never raw Apple response text.
    let delivery = if params.unknown {
        "method_required"
    } else {
        match params.last_error.as_deref() {
            Some("Apple did not send another SMS code.") if params.sms => "sms_not_resent",
            Some("An SMS verification challenge is already active; new delivery is not confirmed.") if params.sms => "sms_already_active",
            Some(_) => "retry",
            None => "challenge_active",
        }
    };
    let answer = relay(json!({"event":"two_factor", "unknown":params.unknown,
        "sms":params.sms, "retry":params.last_error.is_some(), "delivery":delivery,
        "numbers":numbers}))?;
    match field(&answer, "action")? {
        "code" if !params.unknown => {
            let code = field(&answer, "code")?;
            if code.len() == 6 && code.bytes().all(|b| b.is_ascii_digit()) {
                return Ok(SubmitCode(code.into()));
            }
        }
        "sms" => {
            if let Some(number) = params.numbers.iter().find(|n| answer["id"] == n.id) {
                return Ok(SendSms(number.id));
            }
        }
        "devices" => return Ok(SendToDevices),
        "resend" if !params.unknown => return Ok(ResendCode),
        _ => (),
    }
    Ok(Abort)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TeamRow {
    team_id: String,
    name: Option<String>,
    status: Option<String>,
    #[serde(rename = "type")]
    membership_type: Option<String>,
    #[serde(default)]
    memberships: Vec<Membership>,
}

#[derive(Deserialize)]
struct Membership {
    name: Option<String>,
}

/// A well-formed team identifier whose membership Apple does not report as
/// inactive, expired, disabled, revoked or pending.
fn active_team(row: &TeamRow) -> bool {
    let statuses = ["inactive", "expired", "disabled", "revoked", "pending"];
    row.team_id.len() == 10
        && row
            .team_id
            .bytes()
            .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit())
        && !row
            .status
            .as_deref()
            .is_some_and(|s| statuses.contains(&s.to_ascii_lowercase().as_str()))
}

fn personal_team(row: &TeamRow) -> bool {
    active_team(row)
        && (row
            .memberships
            .iter()
            .filter_map(|m| m.name.as_deref())
            .chain(row.membership_type.as_deref())
            .any(|label| {
                let label = label.to_ascii_lowercase();
                label.contains("personal") || label.contains("free")
            })
            || row
                .name
                .as_deref()
                .is_some_and(|name| name.to_ascii_lowercase().ends_with("(personal team)")))
}

fn certificate_data(attributes: &Value) -> Option<Vec<u8>> {
    let text = attributes["certificateContent"]
        .as_str()
        .or_else(|| attributes["certContent"].as_str())?;
    let encoded: String = text
        .lines()
        .filter(|line| !line.starts_with("-----"))
        .flat_map(str::chars)
        .filter(|c| !c.is_ascii_whitespace())
        .collect();
    BASE64_STANDARD
        .decode(encoded)
        .ok()
        .filter(|der| !der.is_empty())
}

fn safe_resource_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 128
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

// Personal Team certificate inventory uses the same JSON:API transport as
// ZagNativeDeveloperPortal. All requests still pass the Rust Apple allowlist.
async fn certificate_response(
    session: &mut DeveloperSession,
    team_id: &str,
    id: Option<&str>,
) -> Result<Value, Report> {
    let base = "https://developerservices2.apple.com/services/v1/certificates";
    let path = if let Some(id) = id {
        if !safe_resource_id(id) {
            bail!("Invalid Apple certificate resource ID");
        }
        format!("{base}/{id}")
    } else {
        base.to_string()
    };
    let mut headers = session.get_headers().await?;
    for (name, value) in [
        ("x-http-method-override", "GET"),
        ("accept-language", "en-us"),
        ("accept", "application/vnd.api+json"),
        ("content-type", "application/vnd.api+json"),
    ] {
        headers.insert(name, reqwest::header::HeaderValue::from_static(value));
    }
    let response = session
        .get_grandslam_client()
        .post(&path)?
        .headers(headers)
        .body(json!({"urlEncodedQueryParams":format!("teamId={team_id}")}).to_string())
        .send()
        .await?
        .error_for_status()?
        .json::<Value>()
        .await?;
    if response["errors"]
        .as_array()
        .is_some_and(|errors| !errors.is_empty())
    {
        bail!("Apple certificate inventory returned an error");
    }
    Ok(response)
}

async fn inventory(
    session: &mut DeveloperSession,
    team_id: &str,
    only: Option<&str>,
) -> Result<Vec<Vec<u8>>, Report> {
    let result = certificate_response(session, team_id, None).await?;
    let rows = result["data"]
        .as_array()
        .filter(|rows| rows.len() <= 32)
        .ok_or_else(|| report!("Missing or oversized Apple certificate inventory"))?;
    let mut certificates = Vec::new();
    for row in rows {
        let id = field(row, "id")?;
        if only.is_some_and(|want| id != want) {
            continue;
        }
        let attributes = &row["attributes"];
        if inactive_status(attributes["status"].as_str()) { continue; }
        if let Some(der) = certificate_data(attributes) {
            certificates.push(der);
            continue;
        }
        let listed_serial = attributes["serialNumber"]
            .as_str()
            .or_else(|| attributes["serialNum"].as_str())
            .ok_or_else(|| report!("Missing Apple certificate metadata"))?;
        let detail = certificate_response(session, team_id, Some(id)).await?;
        let data = &detail["data"];
        let attributes = &data["attributes"];
        let serial = attributes["serialNumber"]
            .as_str()
            .or_else(|| attributes["serialNum"].as_str())
            .ok_or_else(|| report!("Missing Apple certificate detail serial"))?;
        if data["id"] != id
            || !serial
                .trim_start_matches('0')
                .eq_ignore_ascii_case(listed_serial.trim_start_matches('0'))
        {
            bail!("Apple certificate detail did not match its inventory record");
        }
        if inactive_status(attributes["status"].as_str()) { continue; }
        certificates.push(
            certificate_data(attributes)
                .ok_or_else(|| report!("Missing Apple certificate data"))?,
        );
    }
    Ok(certificates)
}

// Read both developer inventory representations before requesting another certificate.
// The legacy iOS development endpoint may contain a certificate omitted by JSON:API.
async fn development_inventory(
    session: &mut DeveloperSession,
    team: &isideload::dev::teams::DeveloperTeam,
) -> Result<Vec<Vec<u8>>, Report> {
    let mut available = inventory(session, &team.team_id, None).await?;
    if let Ok(legacy) = session.list_ios_certs(team).await {
        if legacy.len() <= 32 {
            for row in legacy {
                if row.status.as_deref().is_some_and(|status| {
                    ["revoked", "expired", "disabled", "inactive"].contains(&status.to_ascii_lowercase().as_str())
                }) {
                    continue;
                }
                if let Some(content) = row.cert_content {
                    let der: &[u8] = content.as_ref();
                    if !der.is_empty() && der.len() <= 32 * 1024 && !available.iter().any(|known| known.as_slice() == der) {
                        available.push(der.to_vec());
                    }
                }
            }
        }
    }
    Ok(available)
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct RevocableCertificate {
    serial: String,
    der: Vec<u8>,
    name: String,
}

fn normalized_serial(serial: &str) -> Option<String> {
    if serial.is_empty() || serial.len() > 128 || !serial.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let normalized = serial.trim_start_matches('0').to_ascii_uppercase();
    if normalized.is_empty() { None } else { Some(normalized) }
}

fn inactive_status(status: Option<&str>) -> bool {
    status.is_some_and(|s| ["revoked", "expired", "disabled", "inactive", "invalid", "pending"]
        .contains(&s.to_ascii_lowercase().as_str()))
}

fn add_revocable(candidates: &mut Vec<RevocableCertificate>, serial: String, der: Vec<u8>, name: String) -> Result<(), Report> {
    let Some(normalized) = normalized_serial(&serial) else { return Ok(()); };
    if der.is_empty() || der.len() > 32768 { return Ok(()); }
    if let Some(previous) = candidates.iter().find(|c| normalized_serial(&c.serial).as_deref() == Some(normalized.as_str())) {
        if previous.der != der { bail!("Ambiguous replacement certificate serial"); }
        return Ok(());
    }
    candidates.push(RevocableCertificate { serial, der,
        name: name.chars().filter(|c| !c.is_control()).take(48).collect() });
    Ok(())
}

async fn revocable_inventory(
    session: &mut DeveloperSession,
    team: &isideload::dev::teams::DeveloperTeam,
) -> Result<Vec<RevocableCertificate>, Report> {
    let mut candidates: Vec<RevocableCertificate> = Vec::new();
    // The iOS development-specific endpoint supplies legacy serial/DER pairs.
    if let Ok(rows) = session.list_ios_certs(team).await {
        if rows.len() > 32 { bail!("Oversized replacement certificate inventory"); }
        for row in rows {
            if inactive_status(row.status.as_deref()) { continue; }
            let Some(serial) = row.serial_number else { continue; };
            let Some(content) = row.cert_content else { continue; };
            let der: &[u8] = content.as_ref();
            let name = row.machine_name.or(row.name).unwrap_or_else(|| "Apple Development".into());
            add_revocable(&mut candidates, serial, der.to_vec(), name)?;
        }
    }
    // Some Personal Teams expose their certificates only through JSON:API.
    // Accept explicitly development-typed records, not distribution, unknown
    // types, pending CSRs or records without an issued leaf.
    let json_inventory = certificate_response(session, &team.team_id, None).await?;
    let rows = json_inventory["data"].as_array().filter(|r| r.len() <= 32)
        .ok_or_else(|| report!("Missing replacement certificate inventory"))?;
    for row in rows {
        let attributes = &row["attributes"];
        if inactive_status(attributes["status"].as_str()) { continue; }
        if !matches!(attributes["certificateType"].as_str(), Some("IOS_DEVELOPMENT" | "DEVELOPMENT")) {
            continue;
        }
        let Some(serial) = attributes["serialNumber"].as_str().or_else(|| attributes["serialNum"].as_str()) else { continue; };
        if normalized_serial(serial).is_none() { continue; }
        let der = if let Some(der) = certificate_data(attributes) {
            der
        } else {
            let id = field(row, "id")?;
            let mut details = inventory(session, &team.team_id, Some(id)).await?;
            if details.len() != 1 { continue; }
            details.remove(0)
        };
        let name = attributes["machineName"].as_str()
            .or_else(|| attributes["displayName"].as_str()).or_else(|| attributes["name"].as_str())
            .unwrap_or("Apple Development");
        add_revocable(&mut candidates, serial.to_string(), der, name.to_string())?;
    }
    if candidates.len() > 16 { bail!("Oversized replacement certificate inventory"); }
    Ok(candidates)
}

#[cfg(test)]
mod team_tests {
    use super::*;

    fn row(id: &str, name: &str, status: Option<&str>, kind: Option<&str>, memberships: &[&str]) -> TeamRow {
        TeamRow {
            team_id: id.into(),
            name: Some(name.into()),
            status: status.map(Into::into),
            membership_type: kind.map(Into::into),
            memberships: memberships.iter().map(|m| Membership { name: Some((*m).into()) }).collect(),
        }
    }

    #[test]
    fn free_personal_teams_are_eligible_and_paid_teams_are_not() {
        let free = row("ABCDE12345", "Jane Doe (Personal Team)", Some("active"), Some("Individual"), &["Xcode Free Provisioning Program"]);
        let paid = row("FGHIJ67890", "Jane Doe", Some("active"), Some("Individual"), &["Apple Developer Program"]);
        let company = row("KLMNO13579", "Example Ltd", Some("active"), Some("Company/Organization"), &["Apple Developer Program"]);
        assert!(personal_team(&free) && active_team(&free));
        assert!(!personal_team(&paid) && active_team(&paid));
        assert!(!personal_team(&company) && active_team(&company));
    }

    #[test]
    fn inactive_or_malformed_teams_are_never_active() {
        for status in ["inactive", "Expired", "disabled", "revoked", "pending"] {
            assert!(!active_team(&row("ABCDE12345", "T", Some(status), Some("Individual"), &["Apple Developer Program"])));
            assert!(!personal_team(&row("ABCDE12345", "T (Personal Team)", Some(status), None, &[])));
        }
        for id in ["abcde12345", "ABCDE1234", "ABCDE123456", "ABCDE-1234"] {
            assert!(!active_team(&row(id, "T", Some("active"), None, &[])));
        }
    }
}

#[cfg(test)]
mod replacement_tests {
    use super::*;

    #[test]
    fn replacement_requires_one_explicit_valid_index_and_prepared_csr() {
        let csr = "-----BEGIN CERTIFICATE REQUEST-----\nfixture";
        let machine = "01234567-89AB-CDEF-0123-456789ABCDEF";
        assert_eq!(replacement_choice(&Value::Null, 2).unwrap(), None);
        assert_eq!(replacement_choice(&json!({"revoke":1,"csr":csr,"machine_id":machine}), 2).unwrap(), Some(1));
        for invalid in [
            json!({"revoke":2,"csr":csr,"machine_id":machine}),
            json!({"revoke":-1,"csr":csr,"machine_id":machine}),
            json!({"revoke":"0","csr":csr,"machine_id":machine}),
            json!({"revoke":0,"csr":csr,"machine_id":"bad"}),
            json!({"revoke":0,"csr":"invalid","machine_id":machine}),
            json!({"revoke":0,"csr":csr,"machine_id":machine,"serial":"AB"}),
        ] {
            assert!(replacement_choice(&invalid, 2).is_err());
        }
    }

    #[test]
    fn replacement_serials_are_normalized_but_never_guessed() {
        assert_eq!(normalized_serial("00aBc").as_deref(), Some("ABC"));
        for invalid in ["", "0", "00", "AB:CD", "not-a-serial", " AB"] {
            assert_eq!(normalized_serial(invalid), None);
        }
        assert!(inactive_status(Some("REVOKED")));
        assert!(inactive_status(Some("pending")));
        assert!(!inactive_status(Some("active")));
    }
}

fn replacement_choice(answer: &Value, count: usize) -> Result<Option<usize>, Report> {
    if answer.is_null() { return Ok(None); }
    if answer.as_object().is_none_or(|row| row.len() != 3) {
        bail!("Invalid certificate replacement authorization");
    }
    let index = answer["revoke"].as_u64().and_then(|i| usize::try_from(i).ok())
        .filter(|i| *i < count).ok_or_else(|| report!("Invalid replacement certificate selection"))?;
    let csr = field(answer, "csr")?;
    if csr.len() > 16384 || !csr.starts_with("-----BEGIN CERTIFICATE REQUEST-----") {
        bail!("Invalid replacement certificate request");
    }
    uuid::Uuid::parse_str(field(answer, "machine_id")?)?;
    Ok(Some(index))
}

async fn replace_certificate(
    session: &mut DeveloperSession,
    team: &isideload::dev::teams::DeveloperTeam,
    check_session: impl Fn() -> Result<(), Report>,
    stage: &mut &'static str,
) -> Result<Option<Vec<u8>>, Report> {
    *stage = "Apple certificate replacement inventory";
    check_session()?;
    // Reuse any matching signing identity before offering a destructive action.
    let available = development_inventory(session, team).await?;
    let reuse = relay(json!({"event":"certificate_reuse","certificates":available.iter()
        .map(|der| BASE64_STANDARD.encode(der)).collect::<Vec<_>>()}))?;
    if let Some(index) = reuse["index"].as_u64() {
        return available.get(usize::try_from(index)?).cloned().map(Some)
            .ok_or_else(|| report!("Invalid reusable certificate selection"));
    }
    if !reuse.is_null() { bail!("Invalid certificate reuse response"); }
    let candidates = revocable_inventory(session, team).await?;
    if candidates.is_empty() { return Ok(None); }
    let answer = relay(json!({"event":"certificate_replacement","candidates":candidates.iter()
        .map(|c| json!({"serial":&c.serial,"der":BASE64_STANDARD.encode(&c.der),"name":&c.name}))
        .collect::<Vec<_>>()}))?;
    let Some(index) = replacement_choice(&answer, candidates.len())? else { return Ok(None); };
    let selected = &candidates[index];

    // Re-read the authenticated team inventory after consent, then revoke
    // exactly the selected serial only if its leaf still matches.
    check_session()?;
    let current = revocable_inventory(session, team).await?;
    let current_match = current.iter().filter(|c| normalized_serial(&c.serial) == normalized_serial(&selected.serial))
        .collect::<Vec<_>>();
    if current_match.len() != 1 || current_match[0].der != selected.der {
        bail!("Selected certificate changed before revocation");
    }
    check_session()?;
    *stage = "Apple certificate revocation";
    session.revoke_development_cert(team, &selected.serial, Ios).await?;
    // A successful response alone is not enough to authorize another CSR.
    // Verify disappearance, allowing bounded propagation delay.
    let mut confirmed = false;
    for attempt in 0..3 {
        if attempt != 0 { tokio::time::sleep(std::time::Duration::from_secs(2)).await; }
        check_session()?;
        let current = revocable_inventory(session, team).await?;
        let remaining = development_inventory(session, team).await?;
        if !current.iter().any(|c| normalized_serial(&c.serial) == normalized_serial(&selected.serial))
            && !remaining.iter().any(|der| der == &selected.der) {
            confirmed = true;
            break;
        }
    }
    if !confirmed { bail!("Certificate revocation has not been confirmed"); }
    if relay(json!({"event":"certificate_revoked"}))? != true {
        bail!("Certificate revocation acknowledgement failed");
    }
    check_session()?;
    // At most one replacement CSR; no automatic second revocation or retry.
    *stage = "Apple replacement certificate issuance";
    issue_certificate(session, team, &answer).await.map(Some)
}

fn developer_code(error: &Report) -> Option<i64> {
    error.iter_reports().find_map(|node| {
        match node.downcast_current_context::<isideload::SideloadError>()? {
            isideload::SideloadError::AuthWithMessage(code, _)
            | isideload::SideloadError::DeveloperError(code, _) => Some(*code),
            _ => None,
        }
    })
}

fn plist_blob(row: &Dictionary, key: &str) -> Option<Vec<u8>> {
    match row.get(key)? {
        Plist::Data(bytes) => Some(bytes.clone()),
        Plist::String(encoded) => certificate_data(&json!({"certContent":encoded})),
        _ => None,
    }
    .filter(|bytes| !bytes.is_empty())
}

async fn issue_certificate(
    session: &mut DeveloperSession,
    team: &isideload::dev::teams::DeveloperTeam,
    answer: &Value,
) -> Result<Vec<u8>, Report> {
    let team_id = &team.team_id;
    let csr = field(answer, "csr")?;
    let machine_id = field(answer, "machine_id")?;
    uuid::Uuid::parse_str(machine_id)?;
    let request = session.send_dev_request_no_response(&dev_url("submitDevelopmentCSR", Ios), plist!(dict {
        "teamId": team_id, "csrContent": csr, "machineName": "Zag Loader", "machineId": machine_id,
    })).await;
    let result = match request {
        Ok(result) => result,
        Err(error) => {
            if matches!(developer_code(&error), Some(3540 | 7458 | 7460)) {
                // These submission failures definitively refused this request.
                relay(json!({"event":"certificate_refused"}))?;
            }
            return Err(error);
        }
    };
    let row = result
        .get("certRequest")
        .or_else(|| result.get("certificate"))
        .and_then(Plist::as_dictionary)
        .ok_or_else(|| report!("Missing issuance receipt"))?;
    if let Some(der) =
        plist_blob(row, "certificateContent").or_else(|| plist_blob(row, "certContent"))
    {
        return Ok(der);
    }
    // certRequestId identifies a request, not necessarily a certificate.
    // Reconcile the accepted CSR against the original private key, not a
    // guessed resource identifier. Only read inventory; never resubmit a CSR.
    for attempt in 0..3 {
        if attempt != 0 {
            tokio::time::sleep(std::time::Duration::from_secs(2)).await;
        }
        let available = development_inventory(session, team).await?;
        let answer = relay(json!({"event":"certificate_reconcile","certificates":available.iter()
            .map(|der| BASE64_STANDARD.encode(der)).collect::<Vec<_>>()}))?;
        if let Some(index) = answer["index"].as_u64() {
            return available.get(usize::try_from(index)?)
                .cloned().ok_or_else(|| report!("Invalid issued certificate selection"));
        }
        if !answer.is_null() {
            bail!("Invalid certificate reconciliation response");
        }
    }
    bail!("Accepted certificate request is not yet visible in the inventory")
}

// Publish only fixed stage names. Apple response bodies can contain account or device data.
// Counts are advisory: listAppIds does not guarantee the server's remaining
// rolling-window quota. Match exact identifiers, never wildcard or foreign IDs.
/// Deliberately expose only display fields, never raw Apple responses,
/// internal resource IDs, tokens, certificates or capability dictionaries.
fn read_only_app_id_inventory(response: &Dictionary) -> Result<Value, Report> {
    let rows = response.get("appIds").and_then(Plist::as_array)
        .filter(|rows| rows.len() <= 1000)
        .ok_or_else(|| report!("Missing or oversized App ID inventory"))?;
    let mut identifiers = std::collections::HashSet::new();
    let mut result = Vec::with_capacity(rows.len());
    for row in rows {
        let row = row.as_dictionary().ok_or_else(|| report!("Invalid App ID inventory row"))?;
        let identifier = row.get("identifier").and_then(Plist::as_string)
            .filter(|id| !id.is_empty() && id.len() <= 255 && id.bytes().all(|b| b.is_ascii_alphanumeric() || b".*-".contains(&b)))
            .ok_or_else(|| report!("Invalid App ID identifier"))?;
        if !identifiers.insert(identifier) { bail!("Duplicate App ID inventory identifier"); }
        let name: String = row.get("name").and_then(Plist::as_string).unwrap_or("")
            .chars().filter(|c| !c.is_control()).take(120).collect();
        let expiry = match row.get("expirationDate") {
            Some(Plist::Date(date)) => {
                let time: SystemTime = date.clone().into();
                time.duration_since(SystemTime::UNIX_EPOCH).ok().map(|d| d.as_secs())
            }
            _ => None,
        };
        result.push(json!({"identifier":identifier,"name":name,"expires":expiry}));
    }
    let maximum = response.get("maxQuantity").and_then(Plist::as_unsigned_integer).filter(|v| *v <= 1000);
    let available = response.get("availableQuantity").and_then(Plist::as_signed_integer).filter(|v| (-1000..=1000).contains(v));
    Ok(json!({"maximum":maximum,"available":available,"rows":result}))
}

fn imported_id_counts(
    response: &Dictionary, prefix: &str, team_id: &str, suffixes: &[&str],
) -> Result<(usize, usize, usize), Report> {
    let rows = response.get("appIds").and_then(Plist::as_array)
        .filter(|rows| rows.len() <= 1000)
        .ok_or_else(|| report!("Missing or oversized App ID inventory"))?;
    let mut identifiers = std::collections::HashSet::new();
    for row in rows {
        let row = row.as_dictionary().ok_or_else(|| report!("Invalid App ID inventory row"))?;
        let identifier = row.get("identifier").and_then(Plist::as_string)
            .filter(|id| !id.is_empty())
            .ok_or_else(|| report!("Missing App ID identifier"))?;
        if !identifiers.insert(identifier) {
            bail!("Duplicate App ID inventory identifier");
        }
    }
    let reused = suffixes.iter().filter(|suffix| {
        let identifier = format!("{prefix}.{team_id}{suffix}");
        identifiers.contains(identifier.as_str())
    }).count();
    Ok((identifiers.len(), reused, suffixes.len() - reused))
}

#[cfg(test)]
mod imported_id_tests {
    use super::*;

    #[test]
    fn read_only_inventory_projects_only_display_fields() {
        let mut response = Dictionary::new();
        let mut row = Dictionary::new();
        row.insert("identifier".into(), Plist::String("com.example.Share".into()));
        row.insert("name".into(), Plist::String("Share".into()));
        row.insert("expirationDate".into(), Plist::Date(plist::Date::from_xml_format("2026-11-29T00:00:00Z").unwrap()));
        row.insert("appIdId".into(), Plist::String("opaque-resource".into()));
        row.insert("features".into(), Plist::Dictionary(Dictionary::new()));
        response.insert("appIds".into(), Plist::Array(vec![Plist::Dictionary(row.clone())]));
        response.insert("maxQuantity".into(), Plist::Integer(10u64.into()));
        response.insert("availableQuantity".into(), Plist::Integer(0i64.into()));
        let inventory = read_only_app_id_inventory(&response).unwrap();
        assert_eq!(inventory["maximum"], json!(10));
        assert_eq!(inventory["available"], json!(0));
        assert_eq!(inventory["rows"][0]["identifier"], json!("com.example.Share"));
        assert!(inventory["rows"][0]["expires"].is_u64());
        assert!(inventory["rows"][0].get("appIdId").is_none());
        assert!(inventory["rows"][0].get("features").is_none());
        response.insert("appIds".into(), Plist::Array(vec![Plist::Dictionary(row.clone()), Plist::Dictionary(row)]));
        assert!(read_only_app_id_inventory(&response).is_err());
    }

    #[test]
    fn counts_only_exact_reusable_identifiers() {
        let mut response = Dictionary::new();
        response.insert("appIds".into(), Plist::Array([
            "app.zloader.imported.test.TEAM",
            "app.zloader.imported.test.TEAM.Share",
            "app.zloader.imported.test.OTHER.Notification",
        ].iter().map(|id| {
            let mut row = Dictionary::new();
            row.insert("identifier".into(), Plist::String((*id).into()));
            Plist::Dictionary(row)
        }).collect()));
        assert_eq!(imported_id_counts(&response, "app.zloader.imported.test", "TEAM",
            &["", ".Share", ".Notification"]).unwrap(), (3, 2, 1));
    }

    #[test]
    fn rejects_missing_and_duplicate_inventory() {
        let missing = Dictionary::new();
        assert!(imported_id_counts(&missing, "prefix", "TEAM", &[""]).is_err());
        let mut duplicate = Dictionary::new();
        let mut row = Dictionary::new();
        row.insert("identifier".into(), Plist::String("prefix.TEAM".into()));
        duplicate.insert("appIds".into(), Plist::Array(vec![Plist::Dictionary(row.clone()), Plist::Dictionary(row)]));
        assert!(imported_id_counts(&duplicate, "prefix", "TEAM", &[""]).is_err());
    }
}

/// Platform-specific provisioning names. tvOS shares the development
/// certificate with iOS but registers the Apple TV, its App IDs and profiles
/// under the tvOS developer services, in a separate `app.zagstore.tvos`
/// namespace. It is limited to the plain native flow: no imported apps,
/// inventories, profile refreshes, certificate management or replacement.
struct Platform {
    devices: DeveloperDeviceType,
    device_name: &'static str,
    prefix: &'static str,
    app_name: &'static str,
}

fn platform(config: &Value) -> Result<Platform, Report> {
    let tvos = match config.get("platform") {
        None => false,
        Some(value) if value == "ios" => false,
        Some(value) if value == "tvos" => true,
        Some(_) => bail!("Invalid platform"),
    };
    if !tvos {
        return Ok(Platform { devices: Ios, device_name: "Zag Loader USB Device", prefix: "app.zagstore.ios", app_name: "Zag Store" });
    }
    if config["provider"] != "native" || config["allow_certificate_replacement"] != false
        || ["inventory_only", "authentication_only", "profile_refresh", "certificates_only", "certificate_revoke"]
            .iter().any(|key| config[*key] == true)
        || config.get("imported_prefix").is_some() || config.get("imported_name").is_some()
    {
        bail!("Invalid tvOS provisioning configuration");
    }
    Ok(Platform { devices: Tvos, device_name: "Zag Loader Apple TV", prefix: "app.zagstore.tvos", app_name: "Zag Store TV" })
}

#[cfg(test)]
mod platform_tests {
    use super::*;

    fn base() -> Value {
        json!({"provider": "native", "udid": "x", "suffixes": [""], "allow_certificate_replacement": false, "platform": "tvos"})
    }

    #[test]
    fn ios_is_the_default_and_tvos_is_explicit() {
        assert_eq!(platform(&json!({})).unwrap().prefix, "app.zagstore.ios");
        assert_eq!(platform(&json!({"platform": "ios"})).unwrap().device_name, "Zag Loader USB Device");
        let tv = platform(&base()).unwrap();
        assert!(matches!(tv.devices, Tvos));
        assert_eq!(tv.prefix, "app.zagstore.tvos");
        assert!(platform(&json!({"platform": "watchos"})).is_err());
        assert!(platform(&json!({"platform": 3})).is_err());
    }

    #[test]
    fn tvos_refuses_certificate_changes_and_side_modes() {
        for (key, value) in [
            ("allow_certificate_replacement", json!(true)),
            ("provider", json!("remote")),
            ("certificate_revoke", json!(true)),
            ("certificates_only", json!(true)),
            ("inventory_only", json!(true)),
            ("profile_refresh", json!(true)),
            ("imported_prefix", json!("app.zloader.imported.00000000000000000000000000000000")),
        ] {
            let mut config = base();
            config[key] = value;
            assert!(platform(&config).is_err(), "{key}");
        }
        let mut missing = base();
        missing.as_object_mut().unwrap().remove("allow_certificate_replacement");
        assert!(platform(&missing).is_err());
    }
}

async fn run(stage: &mut &'static str) -> Result<(), Report> {
    if !net_policy::LIVE_NETWORK {
        bail!("Desktop networking was disabled at build time");
    }
    // Keep the pinned ring TLS backend; PQ migration is a separate compatibility change.
    #[allow(deprecated, reason = "Preserve the approved ring TLS backend")]
    let _ = rustls::crypto::ring::default_provider().install_default();
    let config = relay(json!({"event":"configuration"}))?;
    let inventory_only = config["inventory_only"] == true;
    let authentication_only = config["authentication_only"] == true;
    let profile_refresh = config["profile_refresh"] == true;
    if profile_refresh && (!inventory_only || authentication_only || config["certificates_only"] == true
        || config["persistent_session"] != true || config["provider"] != "native") {
        bail!("Invalid profile refresh configuration");
    }
    let certificates_only = config["certificates_only"] == true;
    if config["certificate_revoke"] == true && !certificates_only {
        bail!("Explicit revocation requires certificate management mode");
    }
    if certificates_only && (!inventory_only || authentication_only) {
        bail!("Invalid read-only certificate inventory configuration");
    }
    if authentication_only && (!inventory_only || config["persistent_session"] != true) {
        bail!("Invalid account authentication configuration");
    }
    if inventory_only && (config["provider"] != "native" || config["account_bootstrap"] == true
        || config.get("imported_prefix").is_some() || config["allow_certificate_replacement"] != false) {
        bail!("Invalid read-only App ID inventory configuration");
    }
    let udid = field(&config, "udid")?;
    let platform = platform(&config)?;
    let suffixes = config["suffixes"]
        .as_array()
        .filter(|v| !v.is_empty() && v.len() <= 32)
        .ok_or_else(|| report!("Invalid component list"))?;
    let suffixes: Vec<&str> = suffixes
        .iter()
        .map(|item| {
            item.as_str()
                .filter(|s| {
                    s.is_empty()
                        || (s.len() <= 200
                            && s.starts_with('.')
                            && s[1..].split('.').all(|part| {
                                !part.is_empty()
                                    && part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
                            }))
                })
                .ok_or_else(|| report!("Invalid component identifier"))
        })
        .collect::<Result<_, Report>>()?;
    let imported_prefix = if config.get("imported_prefix").is_some() {
        let prefix = field(&config, "imported_prefix")?;
        let digest = prefix.strip_prefix("app.zloader.imported.")
            .ok_or_else(|| report!("Invalid imported namespace"))?;
        if digest.len() != 32 || !digest.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
            || suffixes.iter().filter(|s| s.is_empty()).count() != 1
            || suffixes.iter().any(|s| s.len() > 180)
            || suffixes.iter().map(|s| s.to_ascii_lowercase()).collect::<std::collections::HashSet<_>>().len() != suffixes.len()
            || config["provider"] != "native" || config["account_bootstrap"] == true
        {
            bail!("Invalid imported provisioning configuration");
        }
        Some(prefix)
    } else {
        None
    };
    let runtime_group = config["runtime_group"] == true;
    if runtime_group && (inventory_only || imported_prefix.is_some()
        || config["provider"] != "native" || !matches!(platform.devices.clone(), Ios)
        || suffixes.len() != 2 || !suffixes.contains(&"") || !suffixes.contains(&".LiveProcess")) {
        bail!("Invalid integrated Store runtime group scope");
    }
    let imported_name = config.get("imported_name").map(|_| field(&config, "imported_name")).transpose()?;
    if let Some(name) = imported_name {
        if imported_prefix.is_none() || name.len() > 36 ||
            !name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b' ') {
            bail!("Invalid imported App ID name");
        }
    }
    let email = field(&config, "email")?;
    let builder = AppleAccount::builder(email);
    *stage = "anisette preflight";
    let builder = match field(&config, "provider")? {
        "native" => {
            let native = NativeAnisette::new()?;
            native.read(true)?;
            builder.anisette_provider(native)
        }
        "remote" => {
            let endpoint = field(&config, "endpoint")?;
            let url = reqwest::Url::parse(endpoint)?;
            net_policy::check_url(&url, &[net_policy::host_of(endpoint)?], "https")?;
            if url.path() != "/" || url.query().is_some() || url.fragment().is_some() {
                bail!("Expected an anisette HTTPS origin");
            }
            builder.anisette_provider(RemoteV3AnisetteProvider::new(
                endpoint,
                Box::new(AnisetteStorage),
                "".into(),
            )?)
        }
        _ => bail!("Unknown anisette provider"),
    };
    // Building the account fetches GrandSlam's URL bag, the first traced request.
    isideload::auth::trace::reset();
    let mut account = builder.build().await?;
    account.set_continuation_observer(std::sync::Arc::new(ContinuationRelay));
    account
        .anisette_generator
        .get_anisette_data(account.grandslam_client.clone())
        .await?;
    let persistent = config["persistent_session"] == true && config["provider"] == "native";
    // One bounded retry per developer-access operation for this whole run.
    let mut retry_budget = isideload::auth::service_retry::Budget::default();
    let mut restored = None;
    if persistent {
        let saved = relay(json!({"event":"saved_session"}))?;
        if !saved.is_null() {
            *stage = "Apple developer session";
            let adsid = field(&saved, "accountID")?.to_owned();
            let expiry = saved["expires"].as_u64().ok_or_else(|| report!("Invalid saved session expiry"))?;
            let token = AppToken { token: field(&saved, "token")?.to_owned(), duration: 0, expiry };
            let now = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH)?.as_secs();
            if expiry <= now + 60 {
                relay(json!({"event":"session_rejected"}))?;
            } else {
                let mut candidate = DeveloperSession::new(token.clone(), adsid.clone(),
                    account.grandslam_client.clone(), account.anisette_generator.clone());
                // Strict read-only validation before any team selection or mutation.
                let result = isideload::auth::service_retry::once(
                    isideload::auth::service_retry::Operation::ListTeams, &mut retry_budget,
                    &mut RetryRelay, &mut TeamList(&mut candidate)).await;
                match result {
                    Ok(dict) => {
                        let rows: Vec<TeamRow> = dict.get_struct("teams")?;
                        restored = Some((adsid, token, candidate, rows));
                    }
                    Err(error) => {
                        // A transient network failure is not evidence of invalid credentials.
                        if developer_code(&error).is_some() || network_hint(&error) ==
                            Some("The server rejected access. Check the provider or sign in again before retrying.") {
                            relay(json!({"event":"session_rejected"}))?;
                        } else { return Err(error); }
                    }
                }
            }
        }
    }
    let (adsid, token, mut session, teams) = if let Some(restored) = restored {
        restored
    } else {
        *stage = "Apple sign-in or verification";
        let password = Zeroizing::new(
            relay(json!({"event":"password"}))?
                .as_str().filter(|value| !value.is_empty())
                .ok_or_else(|| report!("No password"))?.to_string(),
        );
        account.login(&password, two_factor).await?;
        drop(password);
        *stage = "Apple developer session";
        let adsid = account.spd.as_ref().ok_or_else(|| report!("Missing authenticated identity"))?.get_string("adsid")?;
        if adsid.is_empty() { bail!("Missing authenticated identity"); }
        let token = isideload::auth::service_retry::once(
            isideload::auth::service_retry::Operation::AppToken, &mut retry_budget,
            &mut RetryRelay, &mut XcodeToken(&mut account)).await?;
        let mut session = DeveloperSession::new(token.clone(), adsid.clone(),
            account.grandslam_client.clone(), account.anisette_generator.clone());
        let dict = isideload::auth::service_retry::once(
            isideload::auth::service_retry::Operation::ListTeams, &mut retry_budget,
            &mut RetryRelay, &mut TeamList(&mut session)).await?;
        let teams: Vec<TeamRow> = dict.get_struct("teams")?;
        let trace = isideload::auth::trace::entries();
        relay(json!({"event":"sign_in_trace","trace":isideload::auth::trace::summary(&trace)}))?;
        (adsid, token, session, teams)
    };
    drop(account);
    let expires = if token.expiry >= 1_000_000_000_000 { token.expiry / 1000 } else { token.expiry };
    let check_session = || {
        let now = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH)?.as_secs();
        if expires <= now { bail!("Apple developer session expired"); }
        Ok::<(), Report>(())
    };
    check_session()?;
    let portable = if config["account_bootstrap"] == true {
        Some(json!({"accountID": &adsid, "token": &token.token,
                    "expiresAtMs": expires.checked_mul(1000).ok_or_else(|| report!("Invalid token expiry"))?}))
    } else { None };
    let personal: Vec<_> = teams.iter().filter(|row| personal_team(row)).collect();
    // Signing uses free Personal Teams only. When the Apple ID has none but has an
    // active paid Program or organisation team, say so instead of "no team": the
    // sign-in itself succeeded. No paid team identifier or name leaves the engine.
    let paid_only = personal.is_empty() && teams.iter().any(|row| active_team(row) && !personal_team(row));
    let choice = relay(
        json!({"event":"team","account":adsid,"paid_only":paid_only,"teams":personal.iter()
        .map(|t| json!({"id":t.team_id,"name":t.name})).collect::<Vec<_>>()}),
    )?;
    let team_id = &personal
        .iter()
        .find(|t| choice.as_str() == Some(t.team_id.as_str()))
        .ok_or_else(|| report!("Personal Team unavailable"))?
        .team_id;
    let team = isideload::dev::teams::DeveloperTeam {
        team_id: team_id.clone(),
        name: None,
        r#type: None,
        status: None,
    };

    if persistent {
        check_session()?;
        if relay(json!({"event":"session_validated","session":{
            "account":email.to_lowercase(),"accountID":&adsid,"token":&token.token,"expires":expires
        }}))? != true { bail!("Desktop session was not accepted"); }
    }
    drop(token);

    if authentication_only {
        return Ok(());
    }

    if certificates_only {
        *stage = "development certificate inventory";
        check_session()?;
        // Read inventory before any operation. Only the explicitly confirmed
        // standalone revocation branch may mutate Apple certificate state;
        // replacement, issuance, device registration and provisioning are excluded.
        let rows = revocable_inventory(&mut session, &team).await?;
        let certificates: Vec<_> = rows.iter().map(|row| json!({
            "serial": row.serial, "name": row.name, "der": BASE64_STANDARD.encode(&row.der)
        })).collect();
        let answer = relay(json!({"event":"read_only_certificates","rows":certificates}))?;
        if answer == true && config["certificate_revoke"] != true { return Ok(()); }
        if config["certificate_revoke"] != true { bail!("Certificate inventory was not accepted"); }
        let index = answer["revoke"].as_u64().and_then(|i| usize::try_from(i).ok())
            .filter(|i| *i < rows.len()).ok_or_else(|| report!("Invalid explicit certificate revocation"))?;
        let selected = &rows[index];
        check_session()?;
        let current = revocable_inventory(&mut session, &team).await?;
        let matches: Vec<_> = current.iter().filter(|c|
            normalized_serial(&c.serial) == normalized_serial(&selected.serial)).collect();
        if matches.len() != 1 || matches[0].der != selected.der {
            bail!("Selected certificate changed before revocation");
        }
        check_session()?;
        *stage = "Apple certificate revocation";
        session.revoke_development_cert(&team, &selected.serial, Ios).await?;
        for attempt in 0..3 {
            if attempt != 0 { tokio::time::sleep(std::time::Duration::from_secs(2)).await; }
            check_session()?;
            let current = revocable_inventory(&mut session, &team).await?;
            let remaining = development_inventory(&mut session, &team).await?;
            if !current.iter().any(|c| normalized_serial(&c.serial) == normalized_serial(&selected.serial))
                && !remaining.iter().any(|der| der == &selected.der) {
                let certificates: Vec<_> = current.iter().map(|row| json!({
                    "serial": row.serial, "name": row.name, "der": BASE64_STANDARD.encode(&row.der)
                })).collect();
                if relay(json!({"event":"certificate_revocation_result","rows":certificates}))? != true {
                    bail!("Certificate revocation result was not accepted");
                }
                return Ok(());
            }
        }
        bail!("Certificate revocation has not been confirmed");
    }

    if profile_refresh {
        // Only existing identifiers and an existing authenticated certificate.
        // Never register devices/IDs, issue or revoke certificates in this mode.
        *stage = "Refresh certificate inventory";
        check_session()?;
        let available = development_inventory(&mut session, &team).await?;
        if relay(json!({"event":"refresh_certificates","certificates":available.iter()
            .map(|der| BASE64_STANDARD.encode(der)).collect::<Vec<_>>()}))? != true {
            bail!("Original development certificate unavailable");
        }
        *stage = "Refresh device registration";
        check_session()?;
        let devices = session.list_devices(&team, Ios).await?;
        if !devices.iter().any(|device| device.device_number.eq_ignore_ascii_case(udid)
            && !device.status.as_deref().is_some_and(|status| ["disabled","inactive"].contains(&status.to_ascii_lowercase().as_str()))) {
            bail!("Original device registration unavailable");
        }
        let ids = config["refresh_identifiers"].as_array().filter(|rows| !rows.is_empty() && rows.len() <= 32)
            .ok_or_else(|| report!("Invalid refresh identifiers"))?;
        *stage = "Refresh App ID inventory";
        check_session()?;
        let response = session.send_dev_request_no_response(
            &dev_url("listAppIds", Ios), plist!(dict {"teamId": team_id})).await?;
        let rows = response.get("appIds").and_then(Plist::as_array).ok_or_else(|| report!("Missing App ID inventory"))?;
        let mut seen = std::collections::HashSet::new();
        for id in ids {
            let identifier = id.as_str().filter(|id| !id.is_empty() && id.len() <= 255
                && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-'))
                .ok_or_else(|| report!("Invalid refresh identifier"))?;
            if !seen.insert(identifier) { bail!("Duplicate refresh identifier"); }
            let matches: Vec<_> = rows.iter().filter_map(Plist::as_dictionary)
                .filter(|row| row.get("identifier").and_then(Plist::as_string) == Some(identifier)).collect();
            if matches.len() != 1 { bail!("Original App ID unavailable"); }
            let app_id = matches[0].get("appIdId").or_else(|| matches[0].get("appIdentifierId"))
                .and_then(Plist::as_string).ok_or_else(|| report!("Missing registered App ID"))?;
            *stage = "Refresh provisioning profile";
            check_session()?;
            let result = session.send_dev_request_no_response(
                &dev_url("downloadTeamProvisioningProfile", Ios),
                plist!(dict {"teamId": team_id, "appIdId": app_id})).await?;
            let profile = result.get("provisioningProfile").and_then(Plist::as_dictionary)
                .ok_or_else(|| report!("Missing refreshed profile"))?;
            let profile = plist_blob(profile, "encodedProfile").ok_or_else(|| report!("Missing profile data"))?;
            if relay(json!({"event":"refresh_profile","identifier":identifier,"data":BASE64_STANDARD.encode(profile)}))? != true {
                bail!("Refreshed profile rejected");
            }
        }
        return Ok(());
    }

    if inventory_only {
        *stage = "Apple App ID inventory";
        check_session()?;
        let response = session.send_dev_request_no_response(
            &dev_url("listAppIds", Ios), plist!(dict {"teamId": team_id}),
        ).await?;
        let inventory = read_only_app_id_inventory(&response)?;
        if relay(json!({"event":"read_only_app_ids","inventory":inventory}))? != true {
            bail!("App ID inventory was not accepted");
        }
        return Ok(());
    }

    if let Some(credential) = portable {
        if relay(json!({"event":"account_bootstrap","credential":credential}))? != true {
            bail!("Desktop account transfer was not accepted");
        }
    }
    if let Some(prefix) = imported_prefix {
        *stage = "Apple App ID inventory";
        check_session()?;
        let response = session.send_dev_request_no_response(
            &dev_url("listAppIds", Ios),
            plist!(dict {"teamId": team_id}),
        ).await?;
        let (registered, reused, needed) = imported_id_counts(&response, prefix, team_id, &suffixes)?;
        // Optional quota fields are Apple's reported balance, not an
        // estimate derived from the number of inventory rows.
        let maximum = response.get("maxQuantity").and_then(Plist::as_unsigned_integer)
            .filter(|value| *value <= 1000);
        let available = response.get("availableQuantity").and_then(Plist::as_signed_integer)
            .filter(|value| (-1000..=1000).contains(value));
        if relay(json!({"event":"app_id_inventory","registered":registered,
                       "reused":reused,"needed":needed,
                       "maximum":maximum,"available":available}))? != true {
            bail!("App ID inventory confirmation was not accepted");
        }
    }
    let runtime_group_id = format!("group.app.zagstore.runtime.{team_id}");
    if runtime_group && relay(json!({"event":"runtime_group_consent","group":runtime_group_id}))? != true {
        bail!("Runtime group provisioning not authorized");
    }
    // Build 84: Increased Memory Limit for Zag Store and its LiveProcess
    // runtime, only with the user's confirmation. Apple decides; a refusal
    // never stops installation (the profile then simply lacks the grant).
    let memory_limit = runtime_group
        && relay(json!({"event":"memory_capability_consent","capability":"INCREASED_MEMORY_LIMIT"}))? == true;
    // Build 85: Extended Virtual Addressing, asked separately.
    let extended_addressing = runtime_group
        && relay(json!({"event":"memory_capability_consent","capability":"EXTENDED_VIRTUAL_ADDRESSING"}))? == true;
    *stage = "development certificate inventory";
    check_session()?;
    let available = development_inventory(&mut session, &team).await?;
    let answer = relay(json!({"event":"certificate","certificates":available.iter()
        .map(|der| BASE64_STANDARD.encode(der)).collect::<Vec<_>>()}))?;
    let replacement_allowed = !runtime_group && config["provider"] == "native" && config["allow_certificate_replacement"] == true;
    let certificate = if answer == json!({"replacement":true}) && replacement_allowed {
        replace_certificate(&mut session, &team, &check_session, stage).await?
            .ok_or_else(|| report!("No certificate replacement authorized or available"))?
    } else if let Some(index) = answer["index"].as_u64() {
        available
            .get(usize::try_from(index)?)
            .ok_or_else(|| report!("Invalid certificate selection"))?
            .clone()
    } else {
        *stage = "Apple certificate submission or issuance lookup";
        check_session()?;
        match issue_certificate(&mut session, &team, &answer).await {
            Ok(issued) => issued,
            Err(error) if developer_code(&error) == Some(7460) && replacement_allowed => {
                match replace_certificate(&mut session, &team, &check_session, stage).await? {
                    Some(der) => der,
                    None => return Err(error),
                }
            }
            Err(error) if developer_code(&error) == Some(7460) => {
                // No second CSR and no revocation. Reconcile read-only and allow the
                // parent to prove possession of an existing certificate's private key.
                check_session()?;
                let refreshed = match development_inventory(&mut session, &team).await {
                    Ok(rows) => rows,
                    Err(_) => return Err(error),
                };
                let recovery = relay(json!({"event":"certificate_recovery","certificates":refreshed.iter()
                    .map(|der| BASE64_STANDARD.encode(der)).collect::<Vec<_>>()}))?;
                match recovery["index"].as_u64().and_then(|index| usize::try_from(index).ok())
                    .and_then(|index| refreshed.get(index)) {
                    Some(der) => der.clone(),
                    None => return Err(error),
                }
            }
            Err(error) => return Err(error),
        }
    };
    if relay(json!({"event":"certificate_selected", "der":BASE64_STANDARD.encode(&certificate)}))?
        != true
    {
        bail!("Certificate does not belong to the local key");
    }

    *stage = "Apple device registration";
    check_session()?;
    let devices = session.list_devices(&team, platform.devices.clone()).await?;
    if let Some(device) = devices
        .iter()
        .find(|device| device.device_number.eq_ignore_ascii_case(udid))
    {
        if device.status.as_deref().is_some_and(|status| {
            ["disabled", "inactive"].contains(&status.to_ascii_lowercase().as_str())
        }) {
            bail!("The Apple device registration is inactive");
        }
    } else {
        let device = session
            .add_device(&team, platform.device_name, udid, platform.devices.clone())
            .await?;
        if !device.device_number.eq_ignore_ascii_case(udid) {
            bail!("Device registration returned a different UDID");
        }
    }
    *stage = "Apple app identifier registration";
    check_session()?;
    let response = session
        .send_dev_request_no_response(
            &dev_url("listAppIds", platform.devices.clone()),
            plist!(dict {"teamId": team_id}),
        )
        .await?;
    let group = if runtime_group {
        *stage = "Apple runtime App Group registration";
        check_session()?;
        let group = session.ensure_app_group(&team, "Zag Containers Runtime", &runtime_group_id, Ios).await?;
        if group.identifier != runtime_group_id { bail!("Unexpected Apple App Group"); }
        Some(group)
    } else { None };
    for suffix in suffixes {
        *stage = "Apple app identifier registration";
        check_session()?;
        let identifier = format!("{}.{team_id}{suffix}", imported_prefix.unwrap_or(platform.prefix));
        let mut app_id = None;
        if let Some(list) = response.get("appIds") {
            let rows = list
                .as_array()
                .ok_or_else(|| report!("Invalid App ID inventory"))?;
            app_id = rows
                .iter()
                .filter_map(Plist::as_dictionary)
                .find(|row| {
                    row.get("identifier").and_then(Plist::as_string) == Some(identifier.as_str())
                })
                .map(|row| {
                    row.get("appIdId")
                        .or_else(|| row.get("appIdentifierId"))
                        .and_then(Plist::as_string)
                        .map(str::to_string)
                        .ok_or_else(|| report!("Missing registered App ID"))
                })
                .transpose()?;
        } else if response
            .get("resultCode")
            .and_then(Plist::as_signed_integer)
            != Some(0)
        {
            bail!("Missing App ID inventory");
        }
        let app_id = if let Some(app_id) = app_id {
            app_id
        } else {
            let name = if let Some(prefix) = imported_prefix {
                let base = imported_name.map(str::to_owned)
                    .unwrap_or_else(|| format!("zLoader {}", &prefix[prefix.len() - 12..]));
                if suffix.is_empty() {
                    base
                } else {
                    let index = suffix[1..].replace(['.', '-'], " ");
                    let short: String = index.chars().take(40).collect();
                    format!("{base} {short}")
                }
            } else if suffix.is_empty() {
                platform.app_name.to_string()
            } else {
                format!("{} {}", platform.app_name, suffix[1..].replace(['.', '-'], " "))
            };
            let app = session.add_app_id(&team, &name, &identifier, platform.devices.clone()).await?;
            if app.identifier != identifier {
                bail!("Unexpected app identifier");
            }
            app.app_id_id
        };
        if let Some(group) = group.as_ref() {
            *stage = "Apple runtime App Group assignment";
            check_session()?;
            let inventory = session.list_app_ids(&team, Ios).await?;
            let mut component = inventory.app_ids.into_iter()
                .find(|row| row.identifier == identifier && row.app_id_id == app_id)
                .ok_or_else(|| report!("Apple did not return the exact registered runtime App ID"))?;
            component.ensure_group_feature(&mut session, &team).await?;
            check_session()?;
            session.assign_app_group(&team, group, &component, Ios).await?;
            if memory_limit {
                *stage = "Apple memory capability";
                check_session()?;
                let status = match session.add_increased_memory_limit(&team, &component).await {
                    Ok(()) => "requested",
                    Err(_) => "refused",
                };
                let _: Value = relay(json!({"event":"memory_capability","suffix":suffix,"status":status}))?;
            }
            if extended_addressing {
                *stage = "Apple memory capability";
                check_session()?;
                let status = match session.add_memory_capability(&team, &component, "EXTENDED_VIRTUAL_ADDRESSING").await {
                    Ok(()) => "requested",
                    Err(_) => "refused",
                };
                let _: Value = relay(json!({"event":"memory_capability","suffix":suffix,
                    "capability":"EXTENDED_VIRTUAL_ADDRESSING","status":status}))?;
            }
        }
        *stage = "Apple Personal Team profile";
        check_session()?;
        let result = session
            .send_dev_request_no_response(
                &dev_url("downloadTeamProvisioningProfile", platform.devices.clone()),
                {
    let mut body = plist!(dict {
        "teamId": team_id,
        "appIdId": &app_id,
    });

    if matches!(&(platform.devices.clone()), isideload::dev::device_type::DeveloperDeviceType::Tvos) {
        body.insert("DTDK_Platform".into(), Plist::String("tvos".into()));
        body.insert("subPlatform".into(), Plist::String("tvOS".into()));
    }

    body
},
            )
            .await?;
        let profile = result
            .get("provisioningProfile")
            .and_then(Plist::as_dictionary)
            .ok_or_else(|| report!("Missing Apple provisioning profile"))?;
        let profile = plist_blob(profile, "encodedProfile")
            .ok_or_else(|| report!("Missing embedded profile data"))?;
        let _: Value = relay(
            json!({"event":"profile", "suffix":suffix, "data":BASE64_STANDARD.encode(profile)}),
        )?;
    }
    Ok(())
}

fn http_diagnostic(report: &Report)
    -> (Option<u16>, Option<&'static str>)
{
    // GrandSlam service failures (502/503/504, no plist) keep their status;
    // developer-services ones also carry the HTTP error, whose endpoint is kept.
    let service = report.iter_reports().find_map(|node|
        node.downcast_current_context::<isideload::auth::continuation::ServiceUnavailable>().map(|f| f.status));
    for node in report.iter_reports() {
        let direct = node.downcast_current_context::<reqwest::Error>();
        let wrapped = node
            .downcast_current_context::<reqwest_middleware::Error>()
            .and_then(|error| match error {
                reqwest_middleware::Error::Reqwest(reqwest) => Some(reqwest),
                _ => None,
            });

        let Some(error) = direct.or(wrapped) else {
            continue;
        };

        let Some(status) = error.status() else {
            continue;
        };

        let endpoint = error.url().and_then(|url| {
            if url.host_str() != Some("developerservices2.apple.com") {
                return None;
            }

            let path = url.path();

            if path.ends_with("/tvos/listDevices.action") {
                Some("tvos/listDevices")
            } else if path.ends_with("/tvos/addDevice.action") {
                Some("tvos/addDevice")
            } else if path.ends_with("/ios/listDevices.action") {
                Some("ios/listDevices")
            } else if path.ends_with("/ios/addDevice.action") {
                Some("ios/addDevice")
            } else if path.ends_with("/listDevices.action") {
                Some("listDevices")
            } else if path.ends_with("/addDevice.action") {
                Some("addDevice")
            } else {
                None
            }
        });

        return (Some(status.as_u16()), endpoint);
    }

    (service, None)
}

fn network_hint(report: &Report) -> Option<&'static str> {
    use std::error::Error;
    for node in report.iter_reports() {
        if let Some(error) = node.downcast_current_context::<isideload::AuthProtocolError>() {
            return Some(error.guidance());
        }
        if node.downcast_current_context::<isideload::auth::continuation::ServiceUnavailable>().is_some() {
            return Some("The server is temporarily unavailable. Try again later.");
        }
        if let Some(isideload::SideloadError::PlistParseError(kind)) =
            node.downcast_current_context::<isideload::SideloadError>() {
            if kind == "Invalid GrandSlam status" {
                return Some(isideload::AuthProtocolError::InvalidResponse.guidance());
            }
        }
        let direct = node.downcast_current_context::<reqwest::Error>();
        let wrapped = node
            .downcast_current_context::<reqwest_middleware::Error>()
            .and_then(|error| match error {
                reqwest_middleware::Error::Reqwest(reqwest) => Some(reqwest),
                _ => None,
            });
        let Some(error) = direct.or(wrapped) else {
            continue;
        };
        if let Some(status) = error.status() {
            return Some(match status.as_u16() {
                401 | 403 => "The server rejected access. Check the provider or sign in again before retrying.",
                429 => "The server is rate limiting requests. Wait and retry.",
                500..=599 => "The server is temporarily unavailable. Try again later.",
                _ => "The server returned an unexpected HTTP response.",
            });
        }
        if error.is_timeout() {
            return Some("The request timed out. Check connectivity and retry.");
        }
        let mut cause = error.source();
        while let Some(source) = cause {
            if source.is::<rustls::Error>() {
                return Some(
                    "TLS failed. Check the Mac's date, macOS trust settings, or an intercepting proxy.",
                );
            }
            cause = source.source();
        }
        if error.is_connect() {
            return Some(
                "The server could not be reached. Check DNS, connectivity, and firewall settings.",
            );
        }
        return Some(
            "The network response could not be processed. Try again on a stable connection.",
        );
    }
    None
}

#[tokio::main(flavor = "current_thread")]
async fn main() {
    let mut stage = "installer configuration";
    if let Err(error) = run(&mut stage).await {
        let code = developer_code(&error);
        let mut failure = json!({"event":"failure","stage":stage,"code":code,"network_hint":network_hint(&error), "http_status":http_diagnostic(&error).0, "operation":http_diagnostic(&error).1,
            "trace":isideload::auth::trace::summary(&isideload::auth::trace::entries()), "retry_after":isideload::auth::trace::retry_after()});
        // Apple's own message and the response's field names and types, for the
        // sanitised timeline (desktop.py redacts and bounds it) on every platform.
        {
            if let Some(rejection) = isideload::auth::trace::rejection().filter(|r| Some(r.code) == code) {
                let pairs = |fields: &[(String, &'static str)]| fields.iter().map(|(n, t)| json!([n, t])).collect::<Vec<_>>();
                failure["apple_status"] = json!({"operation": rejection.operation, "message": rejection.message,
                    "status_fields": pairs(&rejection.status_fields), "response_fields": pairs(&rejection.response_fields)});
            }
        }
        let _ = writeln!(io::stdout(), "{}", failure);
        std::process::exit(1);
    }
}
