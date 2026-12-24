//! Zag Store fork: one bounded continuation of the sign-in that follows a
//! successful verification.
//!
//! After Apple accepts a verification code the client must sign in again
//! (`LoginState::NeedsLogin`). Apple's edge has been seen answering that
//! immediate SRP init with HTTP 503 text/html, while a manual retry moments
//! later succeeded without a new code. This module allows exactly one delayed
//! retry of that sign-in, and only for that case:
//!
//! - only after an accepted verification code, and once per sign-in;
//! - only when the SRP init request got HTTP 502, 503 or 504 with a body that
//!   is not a GrandSlam plist. Apple's own rejections arrive as plists and are
//!   never retried;
//! - the wait is Apple's `Retry-After` (seconds or HTTP-date) up to
//!   `MAX_DELAY`, otherwise `DEFAULT_DELAY`. A longer `Retry-After` stops the
//!   sign-in instead of retrying earlier than Apple asked;
//! - the observer is asked before the request is sent again, so a cancelled
//!   operation sends nothing more.
//!
//! The retry is a fresh `login_inner`: new Anisette data and a new SRP key with
//! the same ADI device. Verification codes are never resent and ADI state is
//! never touched here.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use reqwest::header::HeaderValue;
use rootcause::prelude::*;

use crate::auth::apple_account::LoginState;

pub const DEFAULT_DELAY: u64 = 10;
pub const MAX_DELAY: u64 = 120;

/// How Apple's `Retry-After` header was given. Never carries header text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RetryAfter {
    Absent,
    Invalid,
    /// Seconds to wait, from either supported format.
    Seconds(u64),
    Date(u64),
}

impl RetryAfter {
    pub fn kind(self) -> &'static str {
        match self {
            Self::Absent => "absent",
            Self::Invalid => "invalid",
            Self::Seconds(_) => "seconds",
            Self::Date(_) => "date",
        }
    }
}

/// Parses `Retry-After`: delay-seconds or an IMF-fixdate HTTP-date
/// (RFC 9110 §10.2.3), relative to `now`. A date in the past is zero.
pub fn parse_retry_after(value: Option<&HeaderValue>, now: SystemTime) -> RetryAfter {
    let Some(value) = value else { return RetryAfter::Absent };
    let Ok(text) = value.to_str() else { return RetryAfter::Invalid };
    let text = text.trim();
    if !text.is_empty() && text.len() <= 12 && text.bytes().all(|b| b.is_ascii_digit()) {
        return text.parse().map(RetryAfter::Seconds).unwrap_or(RetryAfter::Invalid);
    }
    let Some(when) = imf_fixdate(text) else { return RetryAfter::Invalid };
    let now = now.duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    RetryAfter::Date(when.saturating_sub(now))
}

/// "Sun, 06 Nov 1994 08:49:37 GMT" as Unix seconds.
fn imf_fixdate(text: &str) -> Option<u64> {
    let b = text.as_bytes();
    if b.len() != 29 || &b[3..5] != b", " || b[7] != b' ' || b[11] != b' ' || b[16] != b' '
        || b[19] != b':' || b[22] != b':' || &b[25..] != b" GMT"
        || !["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].contains(&&text[..3])
    {
        return None;
    }
    let number = |range: std::ops::Range<usize>| -> Option<u64> {
        let part = &text[range];
        part.bytes().all(|c| c.is_ascii_digit()).then(|| part.parse().ok()).flatten()
    };
    let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    let month = months.iter().position(|m| *m == &text[8..11])? as u64 + 1;
    let (day, year) = (number(5..7)?, number(12..16)?);
    let (hour, minute, second) = (number(17..19)?, number(20..22)?, number(23..25)?);
    if !(1..=31).contains(&day) || year < 1970 || hour > 23 || minute > 59 || second > 60 {
        return None;
    }
    // Days from civil (Howard Hinnant), for the proleptic Gregorian calendar.
    let (y, m) = if month <= 2 { (year - 1, month + 9) } else { (year, month - 3) };
    let era = y / 400;
    let yoe = y - era * 400;
    let doy = (153 * m + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = (era * 146_097 + doe).checked_sub(719_468)?;
    Some(days * 86_400 + hour * 3_600 + minute * 60 + second)
}

/// GrandSlam answered at the HTTP level with 502, 503 or 504 and a body that
/// is not a GrandSlam plist: a service failure, not an Apple rejection.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ServiceUnavailable {
    pub status: u16,
    pub retry_after: RetryAfter,
}

impl std::fmt::Display for ServiceUnavailable {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Apple's sign-in service is temporarily unavailable (HTTP {})", self.status)
    }
}

impl std::error::Error for ServiceUnavailable {}

impl ServiceUnavailable {
    pub fn classify(status: u16, body: &[u8], retry_after: RetryAfter) -> Option<Self> {
        // GrandSlam's own answers are plists with a `Response` envelope.
        let structured = plist::from_bytes::<plist::Dictionary>(body)
            .is_ok_and(|envelope| envelope.contains_key("Response"));
        (matches!(status, 502..=504) && !structured).then_some(Self { status, retry_after })
    }
}

/// Context marking a failure of the SRP init request itself.
#[derive(Debug, Clone, Copy)]
pub struct SrpInitRequest;

impl std::fmt::Display for SrpInitRequest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("SRP init request failed")
    }
}

fn service_failure(report: &Report) -> Option<ServiceUnavailable> {
    report.iter_reports().find_map(|node| node.downcast_current_context::<ServiceUnavailable>().copied())
}

fn at_srp_init(report: &Report) -> bool {
    report.iter_reports().any(|node| node.downcast_current_context::<SrpInitRequest>().is_some())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Plan {
    /// Not a service failure of the SRP init: report it unchanged.
    NotEligible,
    Wait { status: u16, delay: u64, retry_after: RetryAfter },
    /// Apple asked for a longer wait than we may take: stop now.
    Decline { status: u16, retry_after: RetryAfter },
}

pub fn plan(report: &Report) -> Plan {
    let Some(failure) = service_failure(report).filter(|_| at_srp_init(report)) else {
        return Plan::NotEligible;
    };
    let ServiceUnavailable { status, retry_after } = failure;
    match retry_after {
        RetryAfter::Seconds(s) | RetryAfter::Date(s) if s > MAX_DELAY => Plan::Decline { status, retry_after },
        RetryAfter::Seconds(s) | RetryAfter::Date(s) => Plan::Wait { status, delay: s.max(1), retry_after },
        RetryAfter::Absent | RetryAfter::Invalid => Plan::Wait { status, delay: DEFAULT_DELAY, retry_after },
    }
}

/// Everything the observer learns: phases, HTTP status and the wait. No
/// identifiers, credentials or response text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Event {
    Scheduled { status: u16, delay: u64, retry_after: &'static str },
    Declined { status: u16, retry_after: &'static str },
    /// Asked after the wait; an error cancels the sign-in before any request.
    Resuming,
    Outcome { outcome: &'static str, status: Option<u16> },
}

pub trait Observer: Send + Sync {
    fn event(&self, event: &Event) -> Result<(), Report>;
}

/// The step being continued: one sign-in attempt and the wait before it.
#[async_trait::async_trait]
pub(crate) trait Reauthentication: Send {
    /// `continuation` is true for the retry: it must not reuse cached Anisette data.
    async fn attempt(&mut self, continuation: bool) -> Result<LoginState, Report>;
    async fn wait(&mut self, delay: Duration);
    fn observe(&self, event: &Event) -> Result<(), Report>;
}

fn outcome_of(result: &Result<LoginState, Report>) -> (&'static str, Option<u16>) {
    match result {
        Ok(LoginState::LoggedIn) => ("signed_in", None),
        Ok(_) => ("verification_requested", None),
        Err(report) => match service_failure(report) {
            Some(failure) => ("service_unavailable", Some(failure.status)),
            None => ("failed", None),
        },
    }
}

/// The sign-in after an accepted verification. `eligible` is true only once
/// per sign-in, after a successful verification; it is cleared as soon as a
/// continuation is used.
pub(crate) async fn reauthenticate<R: Reauthentication>(step: &mut R, eligible: &mut bool) -> Result<LoginState, Report> {
    let report = match step.attempt(false).await {
        Ok(state) => return Ok(state),
        Err(report) => report,
    };
    if !*eligible {
        return Err(report);
    }
    match plan(&report) {
        Plan::NotEligible => Err(report),
        Plan::Decline { status, retry_after } => {
            *eligible = false;
            step.observe(&Event::Declined { status, retry_after: retry_after.kind() })?;
            Err(report.context(crate::AuthProtocolError::ServiceUnavailableAfterVerification).into_dynamic())
        }
        Plan::Wait { status, delay, retry_after } => {
            *eligible = false;
            step.observe(&Event::Scheduled { status, delay, retry_after: retry_after.kind() })?;
            step.wait(Duration::from_secs(delay)).await;
            step.observe(&Event::Resuming)?;
            let result = step.attempt(true).await;
            let (outcome, status) = outcome_of(&result);
            step.observe(&Event::Outcome { outcome, status })?;
            result.map_err(|report| match status {
                Some(_) => report.context(crate::AuthProtocolError::ServiceUnavailableAfterVerification).into_dynamic(),
                None => report,
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    fn header(text: &str) -> HeaderValue {
        HeaderValue::from_str(text).unwrap()
    }

    fn at(unix: u64) -> SystemTime {
        UNIX_EPOCH + Duration::from_secs(unix)
    }

    fn unavailable(status: u16, retry_after: RetryAfter) -> Report {
        let failure = ServiceUnavailable::classify(status, b"<html>edge</html>", retry_after).expect("service failure");
        Err::<(), _>(failure).context(SrpInitRequest).unwrap_err().into_dynamic()
    }

    /// An Apple rejection: a plist error, as `check_grandslam_error` reports it.
    fn rejection() -> Report {
        report!(crate::SideloadError::AuthWithMessage(-29004, "rejected".into())).into_dynamic()
    }

    #[derive(Default)]
    struct Script {
        results: Vec<Result<LoginState, Report>>,
        attempts: usize,
        waits: Vec<Duration>,
        events: Mutex<Vec<Event>>,
        cancel_on_resume: bool,
    }

    #[async_trait::async_trait]
    impl Reauthentication for Script {
        async fn attempt(&mut self, continuation: bool) -> Result<LoginState, Report> {
            assert_eq!(continuation, self.attempts > 0, "only the retry is a continuation");
            self.attempts += 1;
            self.results.remove(0)
        }
        async fn wait(&mut self, delay: Duration) {
            self.waits.push(delay);
        }
        fn observe(&self, event: &Event) -> Result<(), Report> {
            self.events.lock().unwrap().push(*event);
            if self.cancel_on_resume && *event == Event::Resuming {
                bail!("Sign-in cancelled");
            }
            Ok(())
        }
    }

    async fn run(results: Vec<Result<LoginState, Report>>, eligible: bool, cancel: bool) -> (Result<LoginState, Report>, Script, bool) {
        let mut script = Script { results, cancel_on_resume: cancel, ..Default::default() };
        let mut flag = eligible;
        let result = reauthenticate(&mut script, &mut flag).await;
        (result, script, flag)
    }

    fn guidance(report: &Report) -> bool {
        report.iter_reports().any(|n| matches!(n.downcast_current_context::<crate::AuthProtocolError>(),
            Some(crate::AuthProtocolError::ServiceUnavailableAfterVerification)))
    }

    #[test]
    fn retry_after_accepts_seconds_and_http_dates() {
        let now = at(784_111_717); // Sun, 06 Nov 1994 08:48:37 GMT
        assert_eq!(parse_retry_after(None, now), RetryAfter::Absent);
        assert_eq!(parse_retry_after(Some(&header("30")), now), RetryAfter::Seconds(30));
        assert_eq!(parse_retry_after(Some(&header(" 7 ")), now), RetryAfter::Seconds(7));
        assert_eq!(parse_retry_after(Some(&header("Sun, 06 Nov 1994 08:49:37 GMT")), now), RetryAfter::Date(60));
        assert_eq!(parse_retry_after(Some(&header("Sun, 06 Nov 1994 08:40:00 GMT")), now), RetryAfter::Date(0), "past date");
        assert_eq!(imf_fixdate("Thu, 01 Jan 1970 00:00:00 GMT"), Some(0));
        assert_eq!(imf_fixdate("Tue, 29 Feb 2028 12:00:00 GMT"), Some(1_835_438_400));
        for bad in ["-5", "1.5", "soon", "Sun, 06 Nov 1994 08:49:37 UTC", "Sunday, 06-Nov-94 08:49:37 GMT",
                    "Sun, 06 Xyz 1994 08:49:37 GMT", "Sun, 06 Nov 1994 25:49:37 GMT", ""] {
            assert_eq!(parse_retry_after(Some(&header(bad)), now), RetryAfter::Invalid, "{bad:?}");
        }
    }

    #[test]
    fn only_unstructured_502_503_504_are_service_failures() {
        for status in [502, 503, 504] {
            assert!(ServiceUnavailable::classify(status, b"<html>busy</html>", RetryAfter::Absent).is_some());
            assert!(ServiceUnavailable::classify(status, b"", RetryAfter::Absent).is_some());
        }
        let plist = b"<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Response</key><dict/></dict></plist>";
        assert!(ServiceUnavailable::classify(503, plist, RetryAfter::Absent).is_none(), "structured answer");
        for status in [200, 401, 429, 500, 501, 505] {
            assert!(ServiceUnavailable::classify(status, b"<html/>", RetryAfter::Absent).is_none(), "{status}");
        }
    }

    #[test]
    fn plan_waits_honours_and_declines() {
        assert_eq!(plan(&unavailable(503, RetryAfter::Absent)), Plan::Wait { status: 503, delay: 10, retry_after: RetryAfter::Absent });
        assert_eq!(plan(&unavailable(503, RetryAfter::Invalid)), Plan::Wait { status: 503, delay: 10, retry_after: RetryAfter::Invalid });
        assert_eq!(plan(&unavailable(502, RetryAfter::Seconds(45))), Plan::Wait { status: 502, delay: 45, retry_after: RetryAfter::Seconds(45) });
        assert_eq!(plan(&unavailable(504, RetryAfter::Date(120))), Plan::Wait { status: 504, delay: 120, retry_after: RetryAfter::Date(120) });
        assert_eq!(plan(&unavailable(503, RetryAfter::Seconds(0))), Plan::Wait { status: 503, delay: 1, retry_after: RetryAfter::Seconds(0) });
        assert_eq!(plan(&unavailable(503, RetryAfter::Seconds(121))), Plan::Decline { status: 503, retry_after: RetryAfter::Seconds(121) });
        assert_eq!(plan(&unavailable(503, RetryAfter::Date(3600))), Plan::Decline { status: 503, retry_after: RetryAfter::Date(3600) });
        assert_eq!(plan(&rejection()), Plan::NotEligible, "Apple rejection");
        let complete = report!(ServiceUnavailable { status: 503, retry_after: RetryAfter::Absent }).into_dynamic();
        assert_eq!(plan(&complete), Plan::NotEligible, "not the SRP init request");
        let exhausted = report!("Received 429 Too Many Requests, no retries left").context(SrpInitRequest).into_dynamic();
        assert_eq!(plan(&exhausted), Plan::NotEligible, "the 429 retry is separate");
    }

    #[tokio::test]
    async fn service_failure_then_success_continues_once() {
        let (result, script, eligible) = run(vec![Err(unavailable(503, RetryAfter::Absent)), Ok(LoginState::LoggedIn)], true, false).await;
        assert!(matches!(result, Ok(LoginState::LoggedIn)));
        assert_eq!((script.attempts, script.waits.clone(), eligible), (2, vec![Duration::from_secs(10)], false));
        assert_eq!(*script.events.lock().unwrap(), vec![
            Event::Scheduled { status: 503, delay: 10, retry_after: "absent" },
            Event::Resuming,
            Event::Outcome { outcome: "signed_in", status: None },
        ]);
    }

    #[tokio::test]
    async fn http_502_and_504_continue_like_503() {
        for status in [502, 504] {
            let (result, script, _) = run(vec![Err(unavailable(status, RetryAfter::Seconds(3))), Ok(LoginState::LoggedIn)], true, false).await;
            assert!(result.is_ok());
            assert_eq!((script.attempts, script.waits), (2, vec![Duration::from_secs(3)]));
        }
    }

    #[tokio::test]
    async fn second_service_failure_stops_with_guidance() {
        let (result, script, _) = run(vec![Err(unavailable(503, RetryAfter::Absent)), Err(unavailable(503, RetryAfter::Absent))], true, false).await;
        let report = result.unwrap_err();
        assert!(guidance(&report), "{report:?}");
        assert_eq!(script.attempts, 2, "never a third attempt");
        assert_eq!(script.events.lock().unwrap().last(), Some(&Event::Outcome { outcome: "service_unavailable", status: Some(503) }));
    }

    #[tokio::test]
    async fn rejection_after_continuation_is_reported_unchanged() {
        let (result, script, _) = run(vec![Err(unavailable(503, RetryAfter::Absent)), Err(rejection())], true, false).await;
        let report = result.unwrap_err();
        assert!(!guidance(&report) && format!("{report:?}").contains("-29004"));
        assert_eq!(script.events.lock().unwrap().last(), Some(&Event::Outcome { outcome: "failed", status: None }));
    }

    #[tokio::test]
    async fn apple_rejection_is_never_continued() {
        let (result, script, eligible) = run(vec![Err(rejection())], true, false).await;
        assert!(result.is_err() && !guidance(result.as_ref().unwrap_err()));
        assert_eq!((script.attempts, script.waits.len(), script.events.lock().unwrap().len(), eligible), (1, 0, 0, true));
    }

    #[tokio::test]
    async fn not_eligible_means_no_continuation() {
        // Before verification, after a failed verification, or once already used.
        let (result, script, _) = run(vec![Err(unavailable(503, RetryAfter::Absent))], false, false).await;
        assert!(result.is_err());
        assert_eq!((script.attempts, script.waits.len(), script.events.lock().unwrap().len()), (1, 0, 0));
    }

    #[tokio::test]
    async fn retry_after_beyond_limit_stops_without_retrying() {
        let (result, script, eligible) = run(vec![Err(unavailable(503, RetryAfter::Seconds(600)))], true, false).await;
        assert!(guidance(result.as_ref().unwrap_err()));
        assert_eq!((script.attempts, script.waits.len(), eligible), (1, 0, false));
        assert_eq!(*script.events.lock().unwrap(), vec![Event::Declined { status: 503, retry_after: "seconds" }]);
    }

    #[tokio::test]
    async fn cancellation_during_wait_sends_nothing_more() {
        let (result, script, _) = run(vec![Err(unavailable(503, RetryAfter::Absent)), Ok(LoginState::LoggedIn)], true, true).await;
        assert!(format!("{:?}", result.unwrap_err()).contains("Sign-in cancelled"));
        assert_eq!(script.attempts, 1, "no request after cancellation");
        assert_eq!(script.events.lock().unwrap().last(), Some(&Event::Resuming));
    }

    #[tokio::test]
    async fn success_without_failures_is_unchanged() {
        let (result, script, eligible) = run(vec![Ok(LoginState::LoggedIn)], true, false).await;
        assert!(matches!(result, Ok(LoginState::LoggedIn)));
        assert_eq!((script.attempts, script.waits.len(), script.events.lock().unwrap().len(), eligible), (1, 0, 0, true));
    }

    #[tokio::test]
    async fn new_verification_request_after_continuation_is_passed_on() {
        let (result, script, eligible) = run(vec![Err(unavailable(503, RetryAfter::Absent)), Ok(LoginState::NeedsSMS2FA(1))], true, false).await;
        assert!(matches!(result, Ok(LoginState::NeedsSMS2FA(1))), "the user is asked; no code is sent for them");
        assert!(!eligible, "a later sign-in in the same operation gets no second continuation");
        assert_eq!(script.events.lock().unwrap().last(), Some(&Event::Outcome { outcome: "verification_requested", status: None }));
    }
}
