use rootcause::{
    hooks::{Hooks, context_formatter::ContextFormatterHook},
    prelude::*,
};

// Zag Store fork: macros first, so every module below uses them.
#[macro_use]
mod quiet;
pub mod anisette;
pub mod auth;
pub mod dev;
pub mod net_policy;
pub mod util;

#[derive(Debug, thiserror::Error)]
pub enum SideloadError {
    #[error("Auth error {0}: {1}")]
    AuthWithMessage(i64, String),

    #[error("Plist parse error: {0}")]
    PlistParseError(String),

    #[error("Developer error {0}: {1}")]
    DeveloperError(i64, String),

    #[error("Invalid bundle: {0}")]
    InvalidBundle(String),

}

/// Fixed, credential-free failure categories for desktop sign-in diagnostics.
#[derive(Debug, thiserror::Error)]
pub enum AuthProtocolError {
    #[error("invalid authentication response")]
    InvalidResponse,
    #[error("authentication resynchronisation required")]
    ResynchronisationRequired,
    #[error("invalid or unsupported SRP challenge")]
    InvalidChallenge,
    #[error("sign-in service unavailable after verification")]
    ServiceUnavailableAfterVerification,
}
impl AuthProtocolError {
    pub fn guidance(&self) -> &'static str {
        match self {
            Self::InvalidResponse => "Apple returned an invalid authentication response. Please try again later.",
            Self::ResynchronisationRequired => "Apple requested authentication resynchronisation that this Loader cannot complete.",
            Self::InvalidChallenge => "Apple returned an incomplete or unsupported SRP challenge. Please try again later.",
            Self::ServiceUnavailableAfterVerification => "Your verification code was accepted, but Apple's sign-in service is temporarily unavailable. Please wait a few minutes and try signing in again.",
        }
    }
}

// The default reqwest error formatter sucks and provides no info
struct ReqwestErrorFormatter;

impl ContextFormatterHook<reqwest::Error> for ReqwestErrorFormatter {
    fn display(
        &self,
        report: rootcause::ReportRef<'_, reqwest::Error, markers::Uncloneable, markers::Local>,
        f: &mut std::fmt::Formatter<'_>,
    ) -> std::fmt::Result {
        writeln!(f, "{}", report.format_current_context_unhooked())?;
        let mut source = report.current_context_error_source();
        while let Some(s) = source {
            writeln!(f, "Caused by: {:?}", s)?;
            source = s.source();
        }
        Ok(())
    }

    fn debug(
        &self,
        report: rootcause::ReportRef<'_, reqwest::Error, markers::Uncloneable, markers::Local>,
        f: &mut std::fmt::Formatter<'_>,
    ) -> std::fmt::Result {
        writeln!(f, "{}", report.format_current_context_unhooked())?;
        let mut source = report.current_context_error_source();
        while let Some(s) = source {
            writeln!(f, "Caused by: {:?}", s)?;
            source = s.source();
        }
        Ok(())
    }
}

pub fn init() -> Result<(), Report> {
    Hooks::new()
        .context_formatter::<reqwest::Error, _>(ReqwestErrorFormatter)
        .install()
        .context("Failed to install error reporting hooks")?;

    Ok(())
}
