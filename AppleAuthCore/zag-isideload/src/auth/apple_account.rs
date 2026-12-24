// Provenance note (Zag Store fork): parts of this file closely match code in
// SideStore/apple-private-apis (icloud-auth/src/client.rs), which is licensed under the
// Mozilla Public License 2.0. Until an independent licence review decides,
// this file is treated as MPL-2.0 (see PROVENANCE.md and LICENSE-MPL-2.0):
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#[path = "two_factor.rs"]
mod two_factor;

use std::sync::Arc;
use zeroize::Zeroizing;

use crate::util::callbacks::TwoFactorCallback;
use crate::{
    AuthProtocolError, SideloadError,
    anisette::{AnisetteData, AnisetteDataGenerator},
    auth::{
        builder::AppleAccountBuilder,
        continuation,
        grandslam::{GrandSlam, GrandSlamErrorChecker},
    },
    util::plist::{PlistDataExtract, SensitivePlistAttachment},
};
use aes::{
    Aes256,
    cipher::{block_padding::Pkcs7, consts::U16},
};
use aes_gcm::{AeadInOut, AesGcm, KeyInit, Nonce};
use base64::{Engine, prelude::BASE64_STANDARD};
use cbc::cipher::{BlockModeDecrypt, KeyIvInit};
use hmac::{Hmac, Mac};
use plist::Dictionary;
use plist_macro::plist;
use reqwest::header::{HeaderMap, HeaderValue};
use rootcause::prelude::*;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use srp::{ClientVerifier, groups::G2048};

pub struct AppleAccount {
    pub email: String,
    pub spd: Option<plist::Dictionary>,
    pub anisette_generator: AnisetteDataGenerator,
    pub grandslam_client: Arc<GrandSlam>,
    pub trusted_phone_numbers: Option<Vec<TrustedNumber>>,
    login_state: LoginState,
    last_error: Option<String>,
    err_429_retries: Option<u32>,
    continuation_observer: Option<Arc<dyn continuation::Observer>>,
}

#[derive(Debug, Clone)]
pub enum LoginState {
    LoggedIn,
    NeedsDevice2FA,
    NeedsDevice2FAVerification,
    NeedsSMS2FA(u32),
    NeedsSMS2FAVerification(u32),
    NeedsUnknown2FA,
    NeedsExtraStep(String),
    NeedsLogin,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct TrustedNumber {
    pub number_with_dial_code: String,
    pub last_two_digits: String,
    pub push_mode: String,
    pub id: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TwoFactorCallbackParams {
    pub last_error: Option<String>,
    // If this is true, we don't know what's going to work, so present the user with all the options and let them choose
    pub unknown: bool,
    pub sms: bool,
    pub numbers: Vec<TrustedNumber>,
    pub selected_number_id: Option<u32>,
}

#[derive(Clone, Serialize, Deserialize)]
pub enum TwoFactorCallbackResponse {
    SubmitCode(String),
    SendSms(u32),
    SendToDevices,
    ResendCode,
    Abort,
}

/// Zag Store fork: the code is never shown.
impl std::fmt::Debug for TwoFactorCallbackResponse {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::SubmitCode(_) => write!(f, "SubmitCode(<withheld>)"),
            Self::SendSms(id) => write!(f, "SendSms({id})"),
            Self::SendToDevices => write!(f, "SendToDevices"),
            Self::ResendCode => write!(f, "ResendCode"),
            Self::Abort => write!(f, "Abort"),
        }
    }
}

#[derive(Debug, Clone)]
pub struct SMSTwoFactorError {
    pub code: String,
    pub title: String,
    pub message: String,
}

enum SmsSendOutcome {
    Sent,
    ActiveChallenge,
    StaleNumber(Vec<TrustedNumber>),
    ServiceError(SMSTwoFactorError),
}

// Never expose the returned phone numbers in a diagnostic.
impl std::fmt::Debug for SmsSendOutcome {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Sent => f.write_str("Sent"),
            Self::ActiveChallenge => f.write_str("ActiveChallenge"),
            Self::StaleNumber(_) => f.write_str("StaleNumber(<withheld>)"),
            Self::ServiceError(_) => f.write_str("ServiceError(<withheld>)"),
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SmsChallengeResponse {
    mode: String,
    #[serde(rename = "type")]
    challenge_type: String,
    authentication_type: String,
    trusted_phone_numbers: Vec<TrustedNumber>,
    trusted_phone_number: TrustedNumber,
    security_code: SmsSecurityCode,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SmsSecurityCode {
    length: u8,
    too_many_codes_sent: bool,
    too_many_codes_validated: bool,
    security_code_locked: bool,
    security_code_cooldown: bool,
}

/// Extracts the resync SIM (base64 `X-Apple-I-MD-DATA`) from a GSA response that
/// demands an anisette resync (`Status.hsc == 434`); `None` otherwise.
fn resync_requested(resp: &Dictionary) -> bool {
    resp.get("Status").and_then(plist::Value::as_dictionary)
        .and_then(|status| status.get("hsc"))
        .and_then(|v| v.as_signed_integer().or_else(|| v.as_string()?.parse::<i64>().ok())) == Some(434)
}

fn resync_sim(resp: &plist::Dictionary) -> Option<String> {
    use base64::prelude::*;
    if !resync_requested(resp) {
        return None;
    }
    let status = resp.get("Status")?.as_dictionary()?;
    match status.get("X-Apple-I-MD-DATA")? {
        plist::Value::Data(d) => Some(BASE64_STANDARD.encode(d)),
        plist::Value::String(s) => Some(s.clone()),
        _ => None,
    }
}

/// The trusted number to send an SMS code to. Zag Store fork: the sign-in
/// response does not say which number, so upstream guesses id 1; an account
/// whose numbers are numbered otherwise then fails 2FA. When the account's
/// numbers are known and the guess is not one of them, the first is used.
fn sms_number_id(requested: u32, numbers: Option<&[TrustedNumber]>) -> u32 {
    match numbers {
        Some(numbers) if !numbers.iter().any(|n| n.id == requested) => numbers.first().map_or(requested, |n| n.id),
        _ => requested,
    }
}

/// The login state a completed proof response's `Status` asks for.
///
/// Zag Store fork: upstream treated any `hsc` other than 409 as signed in,
/// so an unexpected status surfaced later as a confusing app-token failure.
/// Now: `au` is handled as upstream does; no `hsc`, or a 2xx `hsc`, is signed
/// in; 409 means a 2FA code was already sent; any other `hsc` is an error
/// (only its number is reported).
fn login_state_for(status: &Dictionary) -> Result<LoginState, Report> {
    if let Some(plist::Value::String(s)) = status.get("au") {
        return Ok(match s.as_str() {
            "trustedDeviceSecondaryAuth" => LoginState::NeedsDevice2FA,
            "secondaryAuth" => LoginState::NeedsSMS2FA(
                1, /* Just start by trying 1, user can correct after */
            ),
            "repair" => LoginState::LoggedIn, // Just means that you don't have 2FA set up
            unknown => LoginState::NeedsExtraStep(unknown.to_string()),
        });
    }
    match status.get("hsc") {
        Some(plist::Value::Integer(hsc)) => match hsc.as_signed() {
            Some(200..=299) => Ok(LoginState::LoggedIn),
            Some(409) => Ok(LoginState::NeedsDevice2FAVerification),
            Some(code) => bail!("Unexpected authentication status {}", code),
            None => bail!("Unexpected authentication status (not a valid integer)"),
        },
        _ => Ok(LoginState::LoggedIn),
    }
}

/// An app token from its dictionary. Zag Store fork: a negative duration or
/// expiry is refused; upstream's `as u64` turned it into a time centuries
/// away.
fn app_token_from(token: &Dictionary) -> Result<AppToken, Report> {
    let unsigned = |key: &str| -> Result<u64, Report> {
        let value = token
            .get_signed_integer(key)
            .context("Failed to get app token time")?;
        u64::try_from(value).map_err(|_| report!("App token {} is negative", key))
    };
    Ok(AppToken {
        token: token
            .get_str("token")
            .context("Failed to get app token string")?
            .to_string(),
        duration: unsigned("duration")?,
        expiry: unsigned("expiry")?,
    })
}

impl AppleAccount {
    /// Create a new AppleAccountBuilder with the given email
    ///
    /// # Arguments
    /// - `email`: The Apple ID email address
    pub fn builder(email: &str) -> AppleAccountBuilder {
        AppleAccountBuilder::new(email)
    }

    /// Build the apple account with the given email
    ///
    /// Reccomended to use the AppleAccountBuilder instead
    /// # Arguments
    /// - `email`: The Apple ID email address
    /// - `anisette_provider`: The anisette provider to use
    pub async fn new(
        email: &str,
        anisette_generator: AnisetteDataGenerator,
        err_429_retries: Option<u32>,
    ) -> Result<Self, Report> {
        let client_info = anisette_generator
            .get_client_info()
            .await
            .context("Failed to get anisette client info")?;

        let grandslam_client = GrandSlam::new(client_info).await?;

        Ok(AppleAccount {
            email: email.to_string(),
            spd: None,
            anisette_generator,
            grandslam_client: Arc::new(grandslam_client),
            login_state: LoginState::NeedsLogin,
            trusted_phone_numbers: None,
            last_error: None,
            err_429_retries,
            continuation_observer: None,
        })
    }

    /// Zag Store fork: receives the post-verification continuation's phases
    /// and may cancel it before its request (see `auth::continuation`).
    pub fn set_continuation_observer(&mut self, observer: Arc<dyn continuation::Observer>) {
        self.continuation_observer = Some(observer);
    }

    /// Log in to the Apple ID account
    /// # Arguments
    /// - `password`: The Apple ID password
    /// - `two_factor_callback`: A callback function that returns the two-factor authentication code
    /// # Errors
    /// Returns an error if the login fails
    pub async fn login<C>(&mut self, password: &str, two_factor_callback: C) -> Result<(), Report>
    where
        C: TwoFactorCallback,
    {
        self.login_impl(password, two_factor_callback).await
    }

    async fn login_impl<C>(&mut self, password: &str, two_factor_callback: C) -> Result<(), Report>
    where
        C: TwoFactorCallback,
    {
        info!("Logging in to Apple ID: {}", censor_email(&self.email));

        self.login_state = self
            .login_inner(password)
            .await
            .context("Failed to log in to Apple ID")?;

        debug!("Initial login successful");

        let mut attempts = 0;
        // Set only by an accepted verification code; one continuation per sign-in.
        let mut continuation_available = false;
        let mut continuation_used = false;

        loop {
            attempts += 1;
            if attempts > 15 {
                bail!(
                    "Couldn't login after 15 attempts, aborting (current state: {:?})",
                    self.login_state
                );
            }
            match self.login_state.clone() {
                LoginState::LoggedIn => {
                    info!("Successfully logged in to Apple ID");
                    return Ok(());
                }
                LoginState::NeedsDevice2FA => {
                    self.update_trusted_numbers().await;
                    self.send_trusted_device_2fa()
                        .await
                        .context("Failed to complete trusted device 2FA")?;
                    self.login_state = LoginState::NeedsDevice2FAVerification;
                }
                LoginState::NeedsDevice2FAVerification => {
                    let response = two_factor_callback(TwoFactorCallbackParams {
                        last_error: self.last_error.clone(),
                        unknown: false,
                        sms: false,
                        numbers: self.trusted_phone_numbers.clone().unwrap_or_default(),
                        selected_number_id: None,
                    })
                    .await?;
                    self.last_error = None;
                    match response {
                        TwoFactorCallbackResponse::SubmitCode(code) => {
                            self.login_state = self
                                .verify_trusted_device_2fa(code)
                                .await
                                .context("Failed to verify trusted device 2FA")?;
                            continuation_available = matches!(self.login_state, LoginState::NeedsLogin) && !continuation_used;
                        }
                        TwoFactorCallbackResponse::SendSms(selected_number_id) => {
                            self.login_state = self.select_number(selected_number_id)?;
                        }
                        TwoFactorCallbackResponse::SendToDevices
                        | TwoFactorCallbackResponse::ResendCode => {
                            self.login_state = LoginState::NeedsDevice2FA;
                        }
                        TwoFactorCallbackResponse::Abort => {
                            bail!("No 2FA code provided, aborting")
                        }
                    }
                }
                LoginState::NeedsSMS2FA(id) => {
                    self.update_trusted_numbers().await;
                    let id = sms_number_id(id, self.trusted_phone_numbers.as_deref());
                    info!("SMS 2FA required");
                    self.login_state = self
                        .send_sms_2fa(id)
                        .await
                        .context("Failed to complete SMS 2FA")?;
                }
                LoginState::NeedsSMS2FAVerification(id) => {
                    let response = two_factor_callback(TwoFactorCallbackParams {
                        unknown: false,
                        last_error: self.last_error.clone(),
                        sms: true,
                        numbers: self.trusted_phone_numbers.clone().unwrap_or_default(),
                        selected_number_id: Some(id),
                    })
                    .await?;
                    self.last_error = None;
                    match response {
                        TwoFactorCallbackResponse::SubmitCode(code) => {
                            self.login_state = self
                                .verify_sms_2fa(code, id)
                                .await
                                .context("Failed to verify SMS 2FA")?;
                            continuation_available = matches!(self.login_state, LoginState::NeedsLogin) && !continuation_used;
                        }
                        TwoFactorCallbackResponse::SendSms(selected_number_id) => {
                            self.login_state = self.select_number(selected_number_id)?;
                        }
                        TwoFactorCallbackResponse::ResendCode => {
                            self.login_state = LoginState::NeedsSMS2FA(id);
                        }
                        TwoFactorCallbackResponse::SendToDevices => {
                            self.login_state = LoginState::NeedsDevice2FA;
                        }
                        TwoFactorCallbackResponse::Abort => {
                            bail!("No 2FA code provided, aborting")
                        }
                    }
                }
                LoginState::NeedsExtraStep(s) => {
                    info!("Additional authentication step required: {}", s);
                    if self.get_pet().is_err() {
                        bail!("Additional authentication required: {}", s);
                    }
                    self.login_state = LoginState::LoggedIn;
                }
                LoginState::NeedsLogin => {
                    debug!("Logging in again...");
                    let mut eligible = std::mem::take(&mut continuation_available);
                    let offered = eligible;
                    let mut step = Reauthenticating { account: self, password };
                    let result = continuation::reauthenticate(&mut step, &mut eligible).await;
                    continuation_used |= offered && !eligible;
                    self.login_state = result.context("Failed to login again")?;
                }
                LoginState::NeedsUnknown2FA => {
                    info!(
                        "The most recently attempted 2FA Method failed, please try a different method."
                    );
                    let response = two_factor_callback(TwoFactorCallbackParams {
                        unknown: true,
                        last_error: self.last_error.clone(),
                        sms: false,
                        numbers: self.trusted_phone_numbers.clone().unwrap_or_default(),
                        selected_number_id: None,
                    })
                    .await?;
                    self.last_error = None;
                    match response {
                        TwoFactorCallbackResponse::SubmitCode(_) => {
                            bail!("Cannot submit code without knowing which method to use");
                        }
                        TwoFactorCallbackResponse::SendSms(selected_number_id) => {
                            self.login_state = self.select_number(selected_number_id)?;
                        }
                        TwoFactorCallbackResponse::SendToDevices => {
                            self.login_state = LoginState::NeedsDevice2FA;
                        }
                        TwoFactorCallbackResponse::ResendCode => {
                            bail!("Cannot resend code without knowing which method to use");
                        }
                        TwoFactorCallbackResponse::Abort => {
                            bail!("No 2FA method selected, aborting");
                        }
                    }
                }
            }
        }
    }

    /// Get the user's first and last name associated with the Apple ID
    pub fn get_name(&self) -> Result<(String, String), Report> {
        let spd = self
            .spd
            .as_ref()
            .ok_or_else(|| report!("SPD not available, cannot get name"))?;

        Ok((spd.get_string("fn")?, spd.get_string("ln")?))
    }

    fn get_pet(&self) -> Result<String, Report> {
        let spd = self
            .spd
            .as_ref()
            .ok_or_else(|| report!("SPD not available, cannot get pet"))?;

        let pet = spd
            .get_dict("t")?
            .get_dict("com.apple.gs.idms.pet")?
            .get_string("token")?;

        Ok(pet)
    }

    async fn login_inner(&mut self, password: &str) -> Result<LoginState, Report> {
        let anisette_data = self
            .anisette_generator
            .get_anisette_data(self.grandslam_client.clone())
            .await
            .context("Failed to get anisette data for login")?;

        let gs_service_url = self.grandslam_client.get_url("gsService")?;
        debug!("GrandSlam service URL: {}", gs_service_url);

        let mut cpd = anisette_data.get_client_provided_data();

        let srp_client = srp::Client::<G2048, Sha256>::new_with_options(false);
        let a = fresh_srp_secret();
        let a_pub = srp_client.compute_public_ephemeral(&a);

        let mut raw_response = self
            .send_init_request(&gs_service_url, &cpd, &a_pub)
            .await
            .context(continuation::SrpInitRequest)?;

        if resync_requested(&raw_response) {
            let sim = resync_sim(&raw_response)
                .ok_or_else(|| report!(AuthProtocolError::ResynchronisationRequired))?;
            debug!("Anisette resync required (hsc 434); syncing then retrying init");
            let fresh_anisette = self
                .anisette_generator
                .resync(&sim)
                .await
                .context("Anisette resync failed")?;
            // The proof request must use the same refreshed CPD as init.
            cpd = fresh_anisette.get_client_provided_data();
            raw_response = self
                .send_init_request(&gs_service_url, &cpd, &a_pub)
                .await
                .context(continuation::SrpInitRequest)
                .context("Failed to send resynced init request")?;
            if resync_requested(&raw_response) {
                bail!(AuthProtocolError::ResynchronisationRequired);
            }
        }
        let response = raw_response
            .check_grandslam_error()
            .context("GrandSlam error during initial login request")?;

        debug!("Login step 1 completed");

        let salt = response
            .get_data("s")
            .context(AuthProtocolError::InvalidChallenge)?;
        let b_pub = response
            .get_data("B")
            .context(AuthProtocolError::InvalidChallenge)?;
        let iters = response
            .get_signed_integer("i")
            .context(AuthProtocolError::InvalidChallenge)?;
        let c = response
            .get_str("c")
            .context(AuthProtocolError::InvalidChallenge)?;
        let selected_protocol = response
            .get_str("sp")
            .context(AuthProtocolError::InvalidChallenge)?;

        debug!(
            "Selected SRP protocol: {}, iterations: {}",
            selected_protocol, iters
        );

        if (selected_protocol != "s2k" && selected_protocol != "s2k_fo")
            || salt.is_empty() || b_pub.is_empty() || c.is_empty()
            || !(1..=i64::from(u32::MAX)).contains(&iters) {
            bail!(AuthProtocolError::InvalidChallenge);
        }

        // Zag Store fork: password-derived buffers are wiped when dropped, on
        // every path, including errors.
        let hashed_password = Zeroizing::new(Sha256::digest(password.as_bytes()).to_vec());

        let password_hash = Zeroizing::new(if selected_protocol == "s2k_fo" {
            hex::encode(&*hashed_password).into_bytes()
        } else {
            hashed_password.to_vec()
        });

        let mut password_buf = Zeroizing::new([0u8; 32]);
        pbkdf2::pbkdf2::<hmac::Hmac<Sha256>>(&password_hash, salt, iters as u32, &mut *password_buf)
            .context("Failed to derive password using PBKDF2")?;

        let verifier = srp_client
            .process_reply(&a, self.email.as_bytes(), &*password_buf, salt, b_pub)
            .context(AuthProtocolError::InvalidChallenge)?;

        let req2 = plist!(dict {
            "Header": {
                "Version": "1.0.1"
            },
            "Request": {
                "M1": verifier.proof().to_vec(), // A2k = client public ephemeral
                "c": c, // c = client proof from step 1
                "cpd": cpd, // cpd = client provided data
                "o": "complete", // o = operation
                "u": self.email.clone(), // u = username
            }
        });

        debug!("Sending proof login request");

        let mut close_headers = HeaderMap::new();
        close_headers.insert("Connection", HeaderValue::from_static("close"));

        let response2 = self
            .grandslam_client
            .plist_request(
                &gs_service_url,
                &req2,
                Some(close_headers),
                self.err_429_retries,
            )
            .await
            .context("Failed to send proof login request")?
            .check_grandslam_error()
            .context("GrandSlam error during proof login request")?;

        debug!("Login step 2 response received, verifying server proof");

        let m2 = response2
            .get_data("M2")
            .context("Failed to parse proof login response")?;
        verifier
            .verify_server(m2)
            .map_err(|e| report!("Negotiation failed, server proof mismatch: {}", e))?;

        debug!("Server proof verified");

        let spd_encrypted = response2
            .get_data("spd")
            .context("Failed to get SPD from login response")?;

        let spd_decrypted = Self::decrypt_cbc(&verifier, spd_encrypted)
            .context("Failed to decrypt SPD from login response")?;
        let spd: plist::Dictionary =
            plist::from_bytes(&spd_decrypted).context("Failed to parse decrypted SPD plist")?;

        self.spd = Some(spd);

        let status = response2
            .get_dict("Status")
            .context("Failed to parse proof login response")?;

        debug!("Login step 2 completed");

        let state = login_state_for(status)?;
        if matches!(state, LoginState::NeedsDevice2FAVerification) {
            info!("2FA code already sent");
            self.update_trusted_numbers().await;
        }
        Ok(state)
    }

    pub async fn get_app_token(&mut self, app: &str) -> Result<AppToken, Report> {
        let app = if app.contains("com.apple.gs.") {
            app.to_string()
        } else {
            format!("com.apple.gs.{}", app)
        };

        let anisette_data = self
            .anisette_generator
            .get_anisette_data(self.grandslam_client.clone())
            .await
            .context("Failed to get anisette data for login")?;

        let spd = self
            .spd
            .as_ref()
            .ok_or_else(|| report!("SPD data not available, cannot get app token"))?;

        let dsid = spd.get_str("adsid").context("Failed to get app token")?;
        let auth_token = spd
            .get_str("GsIdmsToken")
            .context("Failed to get app token")?;
        let session_key = spd.get_data("sk").context("Failed to get app token")?;
        let c = spd.get_data("c").context("Failed to get app token")?;

        let checksum = Hmac::<Sha256>::new_from_slice(session_key)
            .context("Failed to create HMAC for app token checksum")
            .attach_with(|| SensitivePlistAttachment::new(spd.clone()))?
            .chain_update("apptokens".as_bytes())
            .chain_update(dsid.as_bytes())
            .chain_update(app.as_bytes())
            .finalize()
            .into_bytes()
            .to_vec();

        let gs_service_url = self.grandslam_client.get_url("gsService")?;
        let cpd = anisette_data.get_client_provided_data();

        let request = plist!(dict {
            "Header": {
                "Version": "1.0.1"
            },
            "Request": {
                "app": [app.clone()],
                "c": c,
                "checksum": checksum,
                "cpd": cpd,
                "o": "apptokens",
                "u": dsid,
                "t": auth_token
            }
        });

        let resp = self
            .grandslam_client
            .plist_request(&gs_service_url, &request, None, self.err_429_retries)
            .await
            .context("Failed to send app token request")?
            .check_grandslam_error()
            .context("GrandSlam error during app token request")?;

        let encrypted_token = resp
            .get_data("et")
            .context("Failed to get encrypted token")?;

        debug!("Acquired encrypted token for {}", app);
        let decrypted_token = Self::decrypt_gcm(encrypted_token, session_key)
            .context("Failed to decrypt app token")?;
        debug!("Decrypted app token for {}", app);

        let token: Dictionary = plist::from_bytes(&decrypted_token)
            .context("Failed to parse decrypted app token plist")?;

        let status = token
            .get_signed_integer("status-code")
            .context("Failed to get status code from app token")?;
        if status != 200 {
            bail!("App token request failed with status code {}", status);
        }
        let token_dict = token
            .get_dict("t")
            .context("Failed to get token dictionary from app token")?;
        let app_token = token_dict
            .get_dict(&app)
            .context("Failed to get app token string")?;

        let app_token = app_token_from(app_token)?;

        info!("Successfully retrieved app token for {}", app);

        Ok(app_token)
    }

    async fn send_init_request(
        &mut self,
        gs_service_url: &str,
        cpd: &Dictionary,
        a_pub: &[u8],
    ) -> Result<Dictionary, Report> {
        debug!("Sending initial login request");
        let req1 = plist!(dict {
            "Header": {
                "Version": "1.0.1"
            },
            "Request": {
                "A2k": a_pub, // A2k = client public ephemeral
                "cpd": cpd.clone(), // cpd = client provided data
                "o": "init", // o = operation
                "ps": [ // ps = protocols supported
                    "s2k", // password sent as sha256
                    "s2k_fo" // password sent as utf8 hex string of sha256
                ],
                "u": self.email.clone(), // u = username
            }
        });

        Ok(self
            .grandslam_client
            .plist_request(gs_service_url, &req1, None, self.err_429_retries)
            .await
            .context("Failed to send initial login request")?)
    }

    fn create_session_key(usr: &ClientVerifier<Sha256>, name: &str) -> Result<Vec<u8>, Report> {
        Ok(Hmac::<Sha256>::new_from_slice(usr.key())?
            .chain_update(name.as_bytes())
            .finalize()
            .into_bytes()
            .to_vec())
    }

    fn decrypt_cbc(usr: &ClientVerifier<Sha256>, data: &[u8]) -> Result<Vec<u8>, Report> {
        let extra_data_key = Self::create_session_key(usr, "extra data key:")?;
        let extra_data_iv = Self::create_session_key(usr, "extra data iv:")?;
        let extra_data_iv = &extra_data_iv[..16];

        Ok(
            cbc::Decryptor::<aes::Aes256>::new_from_slices(&extra_data_key, extra_data_iv)?
                .decrypt_padded_vec::<Pkcs7>(data)?,
        )
    }

    fn decrypt_gcm(data: &[u8], key: &[u8]) -> Result<Vec<u8>, Report> {
        if data.len() < 3 + 16 + 16 {
            bail!(
                "Encrypted token is too short to be valid (only {} bytes)",
                data.len()
            );
        }
        let header = &data[0..3];
        if header != b"XYZ" {
            bail!(
                "Encrypted token is in an unknown format: {}",
                String::from_utf8_lossy(header)
            );
        }
        let iv = &data[3..19];
        let ciphertext_and_tag = &data[19..];

        if key.len() != 32 {
            bail!("Session key is not the correct length: {} bytes", key.len());
        }
        if iv.len() != 16 {
            bail!("IV is not the correct length: {} bytes", iv.len());
        }

        debug!(
            "Decrypting GCM data with key of length {} and IV of length {}",
            key.len(),
            iv.len()
        );
        let key = aes_gcm::Key::<AesGcm<Aes256, U16>>::try_from(key)?;
        debug!("GCM key created successfully");
        let cipher = AesGcm::<Aes256, U16>::new(&key);
        debug!("GCM cipher initialized successfully");
        let nonce = Nonce::<U16>::try_from(iv)?;
        debug!("GCM nonce created successfully");

        let mut buf = ciphertext_and_tag.to_vec();

        cipher
            .decrypt_in_place(&nonce, header, &mut buf)
            .map_err(|e| report!("Failed to decrypt gcm: {}", e))?;
        debug!("GCM decryption successful");

        Ok(buf)
    }
}

impl std::fmt::Display for AppleAccount {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Apple Account: ")?;
        match self.get_name() {
            Ok((first, last)) => write!(f, "{} {} ", first, last),
            Err(_) => Ok(()),
        }?;
        write!(f, "{} ({:?})", self.email, self.login_state)
    }
}

#[derive(Clone)]
pub struct AppToken {
    pub token: String,
    pub duration: u64,
    pub expiry: u64,
}

/// Zag Store fork: the token is never shown.
impl std::fmt::Debug for AppToken {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AppToken")
            .field("token", &"<withheld>")
            .field("duration", &self.duration)
            .field("expiry", &self.expiry)
            .finish()
    }
}

fn censor_email(email: &str) -> String {
    if std::env::var("DEBUG_SENSITIVE").is_ok() {
        return email.to_string();
    }
    if let Some(at_pos) = email.find('@') {
        let (local, domain) = email.split_at(at_pos);
        if local.len() <= 2 {
            format!("{}***{}", &local[0..1], &domain)
        } else {
            format!(
                "{}***{}{}",
                &local[0..1],
                &local[local.len() - 1..],
                &domain
            )
        }
    } else {
        "***".to_string()
    }
}

/// A new SRP private ephemeral for every sign-in attempt.
fn fresh_srp_secret() -> Vec<u8> {
    (0..32).map(|_| rand::random::<u8>()).collect()
}

/// The sign-in after an accepted verification, for `continuation::reauthenticate`.
/// Each attempt is a whole `login_inner`: fresh Anisette data and SRP key, same
/// ADI device. It never submits a verification code.
struct Reauthenticating<'a> {
    account: &'a mut AppleAccount,
    password: &'a str,
}

#[async_trait::async_trait]
impl continuation::Reauthentication for Reauthenticating<'_> {
    async fn attempt(&mut self, continuation: bool) -> Result<LoginState, Report> {
        if continuation {
            self.account.anisette_generator.discard_cached();
        }
        self.account.login_inner(self.password).await
    }
    async fn wait(&mut self, delay: std::time::Duration) {
        tokio::time::sleep(delay).await;
    }
    fn observe(&self, event: &continuation::Event) -> Result<(), Report> {
        match &self.account.continuation_observer {
            Some(observer) => observer.event(event),
            None => Ok(()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn number(id: u32) -> TrustedNumber {
        TrustedNumber { number_with_dial_code: "+• (•••) •••-••00".into(), last_two_digits: "00".into(), push_mode: "sms".into(), id }
    }

    fn status(entries: &[(&str, plist::Value)]) -> Dictionary {
        entries.iter().map(|(k, v)| (k.to_string(), v.clone())).collect()
    }

    #[test]
    fn resync_requests_are_distinguished_from_ordinary_challenges() {
        for hsc in [plist::Value::Integer(434i64.into()), plist::Value::String("434".into())] {
            let mut response = Dictionary::new();
            response.insert("Status".into(), plist::Value::Dictionary(status(&[
                ("hsc", hsc.clone()),
                ("X-Apple-I-MD-DATA", plist::Value::Data(vec![1, 2, 3])),
            ])));
            assert!(resync_requested(&response));
            assert_eq!(resync_sim(&response).as_deref(), Some("AQID"));
            response.insert("Status".into(), plist::Value::Dictionary(status(&[("hsc", hsc)])));
            assert!(resync_requested(&response));
            assert!(resync_sim(&response).is_none());
        }
        assert!(!resync_requested(&Dictionary::new()));
    }

    #[test]
    fn valid_statuses_keep_their_meaning() {
        let int = |n: i64| plist::Value::Integer(n.into());
        let text = |s: &str| plist::Value::String(s.into());
        assert!(matches!(login_state_for(&status(&[("hsc", int(200))])).unwrap(), LoginState::LoggedIn));
        assert!(matches!(login_state_for(&status(&[])).unwrap(), LoginState::LoggedIn), "no hsc, as upstream");
        assert!(matches!(login_state_for(&status(&[("hsc", int(409))])).unwrap(), LoginState::NeedsDevice2FAVerification));
        assert!(matches!(login_state_for(&status(&[("au", text("trustedDeviceSecondaryAuth")), ("hsc", int(409))])).unwrap(), LoginState::NeedsDevice2FA), "au wins");
        assert!(matches!(login_state_for(&status(&[("au", text("secondaryAuth"))])).unwrap(), LoginState::NeedsSMS2FA(1)));
        assert!(matches!(login_state_for(&status(&[("au", text("repair"))])).unwrap(), LoginState::LoggedIn));
        assert!(matches!(login_state_for(&status(&[("au", text("other"))])).unwrap(), LoginState::NeedsExtraStep(s) if s == "other"));
    }

    #[test]
    fn unexpected_statuses_are_errors_not_sign_ins() {
        let int = |n: i64| plist::Value::Integer(n.into());
        for code in [401, 403, 434, 500, 503, -1] {
            let error = login_state_for(&status(&[("hsc", int(code)), ("em", plist::Value::String("SECRET".into()))])).unwrap_err();
            let rendered = format!("{error:?}");
            assert!(rendered.contains(&code.to_string()) && !rendered.contains("SECRET"), "{rendered}");
        }
        let huge = plist::Value::Integer(u64::MAX.into());
        assert!(login_state_for(&status(&[("hsc", huge)])).is_err());
    }

    fn token(duration: i64, expiry: i64) -> Dictionary {
        status(&[
            ("token", plist::Value::String("T".into())),
            ("duration", plist::Value::Integer(duration.into())),
            ("expiry", plist::Value::Integer(expiry.into())),
        ])
    }

    #[test]
    fn app_token_times_must_not_be_negative() {
        let valid = app_token_from(&token(31_536_000, 1_795_000_000_000)).unwrap();
        assert_eq!((valid.duration, valid.expiry), (31_536_000, 1_795_000_000_000), "valid values unchanged");
        assert!(app_token_from(&token(-1, 1_795_000_000)).is_err());
        assert!(app_token_from(&token(3_600, -5)).is_err(), "previously 18446744073709551611");
        assert!(app_token_from(&token(0, 0)).is_ok(), "zero is the bridge's to judge");
    }

    #[test]
    fn debug_output_withholds_codes_and_tokens() {
        let code = format!("{:?}", TwoFactorCallbackResponse::SubmitCode("123456".into()));
        assert!(!code.contains("123456"), "{code}");
        let token = format!("{:?}", AppToken { token: "TOKEN-VALUE".into(), duration: 1, expiry: 2 });
        assert!(!token.contains("TOKEN-VALUE") && token.contains("expiry: 2"), "{token}");
    }

    #[test]
    fn sms_failures_do_not_report_the_body() {
        let body = r#"{"trustedPhoneNumbers":[{"numberWithDialCode":"+44 SECRET"}]}"#;
        let report = AppleAccount::classify_sms_send_response(500, body, 1).unwrap_err();
        assert!(!format!("{report:?}").contains("SECRET"));
        let report = AppleAccount::parse_sms_error(body.to_string(), 500).unwrap_err();
        assert!(!format!("{report:?}").contains("SECRET"));
    }

    #[test]
    fn sms_goes_to_a_number_the_account_has() {
        assert_eq!(sms_number_id(1, Some(&[number(1), number(2)])), 1, "a valid choice is kept");
        assert_eq!(sms_number_id(2, Some(&[number(1), number(2)])), 2, "the user's choice is kept");
        assert_eq!(sms_number_id(1, Some(&[number(3), number(4)])), 3, "the guess 1 is not a number: the first is used");
        assert_eq!(sms_number_id(1, None), 1, "numbers unknown: unchanged");
        assert_eq!(sms_number_id(1, Some(&[])), 1, "no numbers: unchanged");
    }

    #[test]
    fn upstream_064_stale_number_requires_a_new_explicit_choice() {
        let mut response = serde_json::json!({
            "mode": "sms", "type": "verification", "authenticationType": "hsa2",
            "trustedPhoneNumbers": [number(4), number(5)],
            "trustedPhoneNumber": number(4),
            "securityCode": {"length": 6, "tooManyCodesSent": false,
              "tooManyCodesValidated": false, "securityCodeLocked": false,
              "securityCodeCooldown": false}
        });
        assert!(matches!(AppleAccount::classify_sms_send_response(412, &response.to_string(), 4).unwrap(), SmsSendOutcome::ActiveChallenge));
        let outcome = AppleAccount::classify_sms_send_response(412, &response.to_string(), 1).unwrap();
        assert!(matches!(&outcome, SmsSendOutcome::StaleNumber(numbers) if numbers.iter().map(|n| n.id).collect::<Vec<_>>() == vec![4, 5]));
        assert_eq!(format!("{outcome:?}"), "StaleNumber(<withheld>)");
        assert!(AppleAccount::classify_sms_send_response(412, &response.to_string(), 5).is_err(), "mismatched existing id is not a stale-number challenge");
        assert!(AppleAccount::classify_sms_send_response(500, &response.to_string(), 1).is_err());
        response["securityCode"]["securityCodeCooldown"] = true.into();
        assert!(AppleAccount::classify_sms_send_response(412, &response.to_string(), 1).is_err());
        response["securityCode"]["securityCodeCooldown"] = false.into();
        response["trustedPhoneNumber"] = serde_json::json!(number(9));
        assert!(AppleAccount::classify_sms_send_response(412, &response.to_string(), 1).is_err());
    }
    /// Local Anisette that counts reads and provisioning; one ADI device.
    struct Device {
        reads: Arc<std::sync::atomic::AtomicUsize>,
        provisions: Arc<std::sync::atomic::AtomicUsize>,
    }

    #[async_trait::async_trait]
    impl crate::anisette::AnisetteProvider for Device {
        async fn get_anisette_data(&self) -> Result<crate::anisette::AnisetteDataResponse, Report> {
            let read = self.reads.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            let mut headers = std::collections::HashMap::new();
            for (name, value) in [("X-Apple-I-MD-M", "M".to_string()), ("X-Apple-I-MD", format!("OTP{read}")),
                ("X-Apple-I-MD-RINFO", "17106176".into()), ("X-Apple-I-MD-LU", "LU".into()),
                ("X-Apple-I-Client-Time", "2026-12-24T00:00:00Z".into()), ("X-Apple-I-TimeZone", "UTC".into()),
                ("X-Apple-Locale", "en_US".into()), ("X-MMe-Client-Info", "<info>".into()),
                ("X-Mme-Device-Id", "DEVICE".into())] {
                headers.insert(name.to_string(), value);
            }
            Ok(crate::anisette::AnisetteDataResponse::Data(AnisetteData::from_local_headers(&headers)?))
        }
        async fn get_client_info(&self) -> Result<crate::anisette::AnisetteClientInfo, Report> {
            Ok(crate::anisette::AnisetteClientInfo { client_info: String::new(), user_agent: String::new() })
        }
        async fn provision(&mut self, _: &Arc<GrandSlam>, _: bool) -> Result<(), Report> {
            self.provisions.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            Ok(())
        }
    }

    #[tokio::test]
    async fn every_sign_in_attempt_reads_fresh_anisette_from_the_same_device() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let (reads, provisions) = (Arc::new(AtomicUsize::new(0)), Arc::new(AtomicUsize::new(0)));
        let provider = Device { reads: reads.clone(), provisions: provisions.clone() };
        let generator = AnisetteDataGenerator::new(Arc::new(tokio::sync::RwLock::new(provider)));
        let mut account = AppleAccount {
            email: "user@example.invalid".into(), spd: None, anisette_generator: generator,
            grandslam_client: Arc::new(GrandSlam::offline_for_tests()), trusted_phone_numbers: None,
            login_state: LoginState::NeedsLogin, last_error: None, err_429_retries: None, continuation_observer: None,
        };
        // The offline URL bag has no gsService: each attempt stops after its Anisette read.
        let mut step = Reauthenticating { account: &mut account, password: "not-a-password" };
        use continuation::Reauthentication;
        assert!(step.attempt(false).await.is_err());
        assert!(step.attempt(false).await.is_err());
        assert_eq!(reads.load(Ordering::SeqCst), 1, "ordinary attempts keep the existing 60-second reuse");
        assert!(step.attempt(true).await.is_err());
        assert_eq!(reads.load(Ordering::SeqCst), 2, "the continuation reads fresh data");
        assert_eq!(provisions.load(Ordering::SeqCst), 0, "the ADI device is never reprovisioned or reset");
        let first = account.anisette_generator.get_anisette_data(account.grandslam_client.clone()).await.unwrap();
        account.anisette_generator.discard_cached();
        let second = account.anisette_generator.get_anisette_data(account.grandslam_client.clone()).await.unwrap();
        let (first, second) = (first.get_client_provided_data(), second.get_client_provided_data());
        assert_eq!(first.get("X-Mme-Device-Id"), second.get("X-Mme-Device-Id"), "same ADI identity");
        assert_eq!(first.get("X-Apple-I-MD-M"), second.get("X-Apple-I-MD-M"), "same machine");
        assert_ne!(first.get("X-Apple-I-MD"), second.get("X-Apple-I-MD"), "fresh one-time data");
    }

    #[test]
    fn every_sign_in_attempt_has_a_new_srp_key() {
        let (a, b) = (fresh_srp_secret(), fresh_srp_secret());
        assert_eq!((a.len(), b.len()), (32, 32));
        assert_ne!(a, b);
    }
}
