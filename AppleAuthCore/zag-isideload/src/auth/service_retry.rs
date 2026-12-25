//! Zag Store fork: one bounded retry of a read-only developer-access request
//! when Apple's service answers HTTP 502, 503 or 504.
//!
//! After a successful sign-in, two read-only requests open developer access:
//! the Xcode developer token (GrandSlam `apptokens`) and the team list
//! (developer services `listTeams`). Apple's edge has been seen failing either
//! one with a transient 5xx while a manual retry moments later succeeded.
//!
//! The rules:
//! - Only these two operations, and only for HTTP 502, 503 or 504. For
//!   `apptokens` the body must also not be a GrandSlam plist: Apple's own
//!   answers are never retried. 401, 403, 429, other statuses, Apple result
//!   codes and network errors are reported unchanged.
//! - At most one retry per operation per engine run, tracked by [`Budget`].
//!   The budget is borrowed mutably for the whole retry, so a retry can never
//!   start another one inside it, and a later call for the same operation
//!   (for example, a saved-session check followed by a fresh sign-in) gets no
//!   second retry. The GrandSlam 429 handling and the post-verification
//!   continuation are separate and cover other requests.
//! - The wait is Apple's `Retry-After` (seconds or HTTP-date) up to
//!   [`MAX_DELAY`], otherwise [`DEFAULT_DELAY`]. A longer `Retry-After` stops
//!   without retrying earlier than Apple asked.
//! - The [`Pacer`] is told before the wait, performs the wait (and must return
//!   an error as soon as the operation is cancelled), and is asked again
//!   before the request is repeated. A cancelled operation sends nothing more.
//! - A retry repeats only the failed request with the same authenticated
//!   session. It never signs in again, never sends a verification code, never
//!   touches Anisette or ADI state, and is never used for certificate, device
//!   or App ID changes.
use std::time::Duration;

use rootcause::prelude::*;

pub use crate::auth::continuation::{DEFAULT_DELAY, MAX_DELAY, RetryAfter, ServiceUnavailable};

/// The read-only developer-access requests that may be retried once.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Operation {
    /// GrandSlam `apptokens` for `xcode.auth`.
    AppToken,
    /// Developer services `listTeams`.
    ListTeams,
}

impl Operation {
    /// The diagnostic name (lowercase, as the timelines expect).
    pub fn name(self) -> &'static str {
        match self {
            Self::AppToken => "apptokens",
            Self::ListTeams => "list-teams",
        }
    }

    fn index(self) -> usize {
        match self {
            Self::AppToken => 0,
            Self::ListTeams => 1,
        }
    }
}

/// One retry per operation for the whole engine run.
#[derive(Debug, Default)]
pub struct Budget {
    spent: [bool; 2],
}

impl Budget {
    pub fn available(&self, operation: Operation) -> bool {
        !self.spent[operation.index()]
    }

    fn spend(&mut self, operation: Operation) {
        self.spent[operation.index()] = true;
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Plan {
    /// Not a 502, 503 or 504 service failure: report it unchanged.
    NotEligible,
    Wait { status: u16, delay: u64, retry_after: RetryAfter },
    /// Apple asked for a longer wait than we may take: stop now.
    Decline { status: u16, retry_after: RetryAfter },
}

fn service_failure(report: &Report) -> Option<ServiceUnavailable> {
    report.iter_reports().find_map(|node| node.downcast_current_context::<ServiceUnavailable>().copied())
}

pub fn plan(report: &Report) -> Plan {
    let Some(ServiceUnavailable { status, retry_after }) = service_failure(report) else {
        return Plan::NotEligible;
    };
    if !matches!(status, 502..=504) {
        return Plan::NotEligible;
    }
    match retry_after {
        RetryAfter::Seconds(s) | RetryAfter::Date(s) if s > MAX_DELAY => Plan::Decline { status, retry_after },
        RetryAfter::Seconds(s) | RetryAfter::Date(s) => Plan::Wait { status, delay: s.max(1), retry_after },
        RetryAfter::Absent | RetryAfter::Invalid => Plan::Wait { status, delay: DEFAULT_DELAY, retry_after },
    }
}

/// Everything the pacer learns: the operation, HTTP status, the wait and the
/// outcome. No identifiers, credentials or response text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Event {
    Scheduled { operation: Operation, status: u16, delay: u64, retry_after: &'static str },
    Declined { operation: Operation, status: u16, retry_after: &'static str },
    /// Asked after the wait; an error cancels before the request is repeated.
    Resuming { operation: Operation },
    Outcome { operation: Operation, outcome: &'static str, status: Option<u16> },
}

/// The caller's side: report events and wait. `wait` must return an error as
/// soon as the operation is cancelled, and then no request is sent.
#[async_trait::async_trait]
pub trait Pacer: Send {
    fn observe(&mut self, event: &Event) -> Result<(), Report>;
    async fn wait(&mut self, operation: Operation, delay: Duration) -> Result<(), Report>;
}

/// The read-only request being retried.
#[async_trait::async_trait]
pub trait Step: Send {
    type Output: Send;
    async fn attempt(&mut self) -> Result<Self::Output, Report>;
}

fn outcome_of<T>(result: &Result<T, Report>) -> (&'static str, Option<u16>) {
    match result {
        Ok(_) => ("succeeded", None),
        Err(report) => match service_failure(report) {
            Some(failure) => ("service_unavailable", Some(failure.status)),
            None => ("failed", None),
        },
    }
}

/// Runs `step`, and at most once more after a 502, 503 or 504 service failure.
pub async fn once<S: Step, P: Pacer>(
    operation: Operation,
    budget: &mut Budget,
    pacer: &mut P,
    step: &mut S,
) -> Result<S::Output, Report> {
    let report = match step.attempt().await {
        Ok(value) => return Ok(value),
        Err(report) => report,
    };
    if !budget.available(operation) {
        return Err(report);
    }
    match plan(&report) {
        Plan::NotEligible => Err(report),
        Plan::Decline { status, retry_after } => {
            budget.spend(operation);
            pacer.observe(&Event::Declined { operation, status, retry_after: retry_after.kind() })?;
            Err(report)
        }
        Plan::Wait { status, delay, retry_after } => {
            budget.spend(operation);
            pacer.observe(&Event::Scheduled { operation, status, delay, retry_after: retry_after.kind() })?;
            pacer.wait(operation, Duration::from_secs(delay)).await?;
            pacer.observe(&Event::Resuming { operation })?;
            let result = step.attempt().await;
            let (outcome, status) = outcome_of(&result);
            pacer.observe(&Event::Outcome { operation, outcome, status })?;
            result
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unavailable(status: u16, retry_after: RetryAfter) -> Report {
        report!(ServiceUnavailable { status, retry_after }).into_dynamic()
    }

    /// An HTTP-level failure that is not 502, 503 or 504.
    fn http(status: u16) -> Report {
        report!("Developer request failed").attach(format!("HTTP {status}")).into_dynamic()
    }

    /// An Apple developer-services rejection (resultCode).
    fn apple_code() -> Report {
        report!(crate::SideloadError::DeveloperError(-22411, "rejected".into())).into_dynamic()
    }

    #[derive(Default)]
    struct Script {
        results: Vec<Result<&'static str, Report>>,
        attempts: usize,
    }

    #[async_trait::async_trait]
    impl Step for Script {
        type Output = &'static str;
        async fn attempt(&mut self) -> Result<&'static str, Report> {
            self.attempts += 1;
            assert!(!self.results.is_empty(), "no further request may be sent");
            self.results.remove(0)
        }
    }

    #[derive(Default)]
    struct Recorder {
        events: Vec<Event>,
        waits: Vec<Duration>,
        cancel_in_wait: bool,
        cancel_on_resume: bool,
    }

    #[async_trait::async_trait]
    impl Pacer for Recorder {
        fn observe(&mut self, event: &Event) -> Result<(), Report> {
            self.events.push(*event);
            if self.cancel_on_resume && matches!(event, Event::Resuming { .. }) {
                bail!("Sign-in cancelled");
            }
            Ok(())
        }
        async fn wait(&mut self, _: Operation, delay: Duration) -> Result<(), Report> {
            self.waits.push(delay);
            if self.cancel_in_wait {
                bail!("Sign-in cancelled");
            }
            Ok(())
        }
    }

    async fn run(operation: Operation, results: Vec<Result<&'static str, Report>>, pacer: &mut Recorder)
        -> (Result<&'static str, Report>, usize) {
        let mut budget = Budget::default();
        let mut script = Script { results, ..Default::default() };
        let result = once(operation, &mut budget, pacer, &mut script).await;
        (result, script.attempts)
    }

    #[tokio::test]
    async fn transient_failure_then_success_retries_once() {
        for operation in [Operation::AppToken, Operation::ListTeams] {
            let mut pacer = Recorder::default();
            let (result, attempts) = run(operation, vec![Err(unavailable(503, RetryAfter::Absent)), Ok("teams")], &mut pacer).await;
            assert_eq!(result.unwrap(), "teams");
            assert_eq!((attempts, pacer.waits.clone()), (2, vec![Duration::from_secs(10)]));
            assert_eq!(pacer.events, vec![
                Event::Scheduled { operation, status: 503, delay: 10, retry_after: "absent" },
                Event::Resuming { operation },
                Event::Outcome { operation, outcome: "succeeded", status: None },
            ]);
        }
    }

    #[tokio::test]
    async fn http_502_and_504_retry_like_503() {
        for status in [502, 504] {
            let mut pacer = Recorder::default();
            let (result, attempts) = run(Operation::ListTeams, vec![Err(unavailable(status, RetryAfter::Seconds(3))), Ok("ok")], &mut pacer).await;
            assert!(result.is_ok());
            assert_eq!((attempts, pacer.waits), (2, vec![Duration::from_secs(3)]));
        }
    }

    #[tokio::test]
    async fn repeated_failure_stops_after_the_one_retry() {
        let mut pacer = Recorder::default();
        let (result, attempts) = run(Operation::ListTeams,
            vec![Err(unavailable(503, RetryAfter::Absent)), Err(unavailable(503, RetryAfter::Absent))], &mut pacer).await;
        assert!(service_failure(&result.unwrap_err()).is_some(), "the service failure is reported");
        assert_eq!(attempts, 2, "never a third request");
        assert_eq!(pacer.events.last(), Some(&Event::Outcome { operation: Operation::ListTeams, outcome: "service_unavailable", status: Some(503) }));
    }

    #[tokio::test]
    async fn cancellation_during_the_wait_sends_nothing_more() {
        let mut pacer = Recorder { cancel_in_wait: true, ..Default::default() };
        let (result, attempts) = run(Operation::AppToken, vec![Err(unavailable(503, RetryAfter::Absent))], &mut pacer).await;
        assert!(format!("{:?}", result.unwrap_err()).contains("cancelled"));
        assert_eq!(attempts, 1);
        assert_eq!(pacer.events, vec![Event::Scheduled { operation: Operation::AppToken, status: 503, delay: 10, retry_after: "absent" }]);
    }

    #[tokio::test]
    async fn cancellation_before_resuming_sends_nothing_more() {
        let mut pacer = Recorder { cancel_on_resume: true, ..Default::default() };
        let (result, attempts) = run(Operation::ListTeams, vec![Err(unavailable(502, RetryAfter::Absent))], &mut pacer).await;
        assert!(result.is_err());
        assert_eq!(attempts, 1);
    }

    #[tokio::test]
    async fn retry_after_is_honoured_up_to_the_limit() {
        for (given, expected) in [(RetryAfter::Seconds(45), 45), (RetryAfter::Date(120), 120), (RetryAfter::Seconds(0), 1),
                                  (RetryAfter::Date(0), 1), (RetryAfter::Invalid, 10), (RetryAfter::Absent, 10)] {
            let mut pacer = Recorder::default();
            let (result, _) = run(Operation::ListTeams, vec![Err(unavailable(503, given)), Ok("ok")], &mut pacer).await;
            assert!(result.is_ok());
            assert_eq!(pacer.waits, vec![Duration::from_secs(expected)], "{given:?}");
        }
    }

    #[tokio::test]
    async fn a_longer_retry_after_stops_without_retrying() {
        for given in [RetryAfter::Seconds(121), RetryAfter::Date(3600)] {
            let mut pacer = Recorder::default();
            let (result, attempts) = run(Operation::AppToken, vec![Err(unavailable(503, given))], &mut pacer).await;
            assert!(service_failure(&result.unwrap_err()).is_some());
            assert_eq!((attempts, pacer.waits.len()), (1, 0));
            assert_eq!(pacer.events, vec![Event::Declined { operation: Operation::AppToken, status: 503, retry_after: given.kind() }]);
        }
    }

    #[tokio::test]
    async fn other_failures_are_never_retried() {
        for report in [http(401), http(403), http(429), http(500), http(501), apple_code(),
                       unavailable(500, RetryAfter::Absent), unavailable(505, RetryAfter::Absent)] {
            let mut pacer = Recorder::default();
            let (result, attempts) = run(Operation::ListTeams, vec![Err(report)], &mut pacer).await;
            assert!(result.is_err());
            assert_eq!((attempts, pacer.events.len(), pacer.waits.len()), (1, 0, 0));
        }
        // A structured GrandSlam answer is Apple's decision, not a service failure.
        let plist = b"<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Response</key><dict/></dict></plist>";
        assert!(ServiceUnavailable::classify(503, plist, RetryAfter::Absent).is_none());
    }

    #[tokio::test]
    async fn the_budget_allows_one_retry_per_operation_per_run() {
        let mut budget = Budget::default();
        let mut pacer = Recorder::default();
        let mut first = Script { results: vec![Err(unavailable(503, RetryAfter::Absent)), Ok("ok")], ..Default::default() };
        assert!(once(Operation::ListTeams, &mut budget, &mut pacer, &mut first).await.is_ok());
        // The same operation later in the run (e.g. after a saved-session check): no second retry.
        let mut second = Script { results: vec![Err(unavailable(503, RetryAfter::Absent))], ..Default::default() };
        assert!(once(Operation::ListTeams, &mut budget, &mut pacer, &mut second).await.is_err());
        assert_eq!(second.attempts, 1);
        // The other operation keeps its own single retry.
        let mut token = Script { results: vec![Err(unavailable(504, RetryAfter::Absent)), Ok("token")], ..Default::default() };
        assert!(once(Operation::AppToken, &mut budget, &mut pacer, &mut token).await.is_ok());
        assert_eq!(token.attempts, 2);
        assert_eq!(pacer.waits.len(), 2, "one wait per operation");
        // A declined retry also spends the budget.
        let mut budget = Budget::default();
        let mut declined = Script { results: vec![Err(unavailable(503, RetryAfter::Seconds(600)))], ..Default::default() };
        assert!(once(Operation::AppToken, &mut budget, &mut pacer, &mut declined).await.is_err());
        assert!(!budget.available(Operation::AppToken) && budget.available(Operation::ListTeams));
    }
}
