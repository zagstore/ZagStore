"""Bounded, local JSON prompt transport for the macOS graphical installer.

Only prompts/results use the original stdout pipe. Ordinary Python and child
process stdout is redirected to stderr so it cannot forge a trusted UI prompt.
The protocol carries no passwords to the website and never writes a secret to
the log stream. This is an opt-in replacement for interactive Terminal prompts.
"""

import json
import re
import os
import sys
import selectors
import subprocess
import time

MAX_REPLY = 4096


# A sign-in trace names each request's operation and status with its content
# type, size, protocol, duration and clock offset: no other characters occur.
TRACE_PATTERN = re.compile(r"[A-Za-z0-9 ()>,./+:-]{1,4000}")
RETRY_AFTER_PATTERN = re.compile(r"\d{1,6}|[A-Z][a-z]{2}, \d{2} [A-Z][a-z]{2} \d{4} \d{2}:\d{2}:\d{2} GMT")
# The request operations the engine (auth::trace) and the Windows ADI transport name.
TRACE_OPERATIONS = frozenset({
    "lookup", "srp-init", "srp-complete", "reauth-srp-init", "reauth-srp-complete", "apptokens", "gsservice",
    "start-provisioning", "finish-provisioning", "code-submission", "sms-delivery", "verification-request",
    "developer-services", "anisette-provider",
})
_TRACE_STEP = re.compile(r"([a-z-]{1,40}) ([1-5][0-9]{2})(?: \((.{0,400})\))?")
_TRACE_META = re.compile(
    r"[a-z0-9][a-z0-9.+-]{0,30}/[a-z0-9][a-z0-9.+-]{0,40}"            # content type
    r"|retry-after (?:\d{1,6}|[A-Z][a-z]{2}, \d{2} [A-Z][a-z]{2} \d{4} \d{2}:\d{2}:\d{2} GMT)"
    r"|\d{1,12} B|\d{1,9} ms|skew [+-]\d{1,9}s|h2|http/1\.1|other|new|reused|tx \d{1,3}")


def sanitized_trace(value):
    """Operation, HTTP status and allowlisted request metadata only.

    Each step is rebuilt from its parts: an unknown operation drops the step,
    and any metadata that is not a content type, Retry-After value, size,
    duration, clock skew or protocol word is dropped. None if nothing is left."""
    if not isinstance(value, str) or not TRACE_PATTERN.fullmatch(value):
        return None
    steps = []
    for part in value.split(" > ")[:64]:
        match = _TRACE_STEP.fullmatch(part.strip())
        if not match or match.group(1) not in TRACE_OPERATIONS:
            continue
        meta = [item for item in (match.group(3) or "").split(", ") if _TRACE_META.fullmatch(item)]
        steps.append(f"{match.group(1)} {match.group(2)}" + (f" ({', '.join(meta)})" if meta else ""))
    return " > ".join(steps) or None


# Interface text. A UIText is the English message (shown in diagnostics and to
# older interfaces) that also carries its catalogue parts: each part is a
# template from Localizations/en.lproj with its parameters, or verbatim
# technical text. The interfaces translate each template and insert the
# parameters unchanged, so no assembled sentence is ever a catalogue key.
# Windows wording is chosen here, so both interfaces receive the template they
# translate (the Windows interface no longer needs to rewrite the English).
WINDOWS_WORDING = (("this Mac", "this PC"), ("Mac signing identity", "original signing identity"),
                   ("Mac's date, macOS trust settings", "PC's date, Windows trust settings"),
                   ("Keychain", "Windows credential store"))
MAX_TEXT_PARTS = 32
# l10n: shown
PAID_TEAM_GUIDANCE = ("Your Apple ID signed in, but it has only a paid Apple Developer Program team. This version of Zag Loader"
                      " signs apps only with a free Personal Team, so nothing was changed. Support for paid teams is planned.")


def platform_wording(text):
    if sys.platform == "win32":
        for mac, windows in WINDOWS_WORDING:
            text = text.replace(mac, windows)
    return text


def _filled(template, args):
    return re.sub(r"\{([0-9])\}", lambda m: args[int(m[1])] if int(m[1]) < len(args) else m[0], template)


class UIText(str):
    __slots__ = ("parts",)

    def __new__(cls, text, parts):
        value = super().__new__(cls, text)
        value.parts = tuple(parts)
        return value


def _argument(value):
    if isinstance(value, UIText) and len(value.parts) == 1 and "t" in value.parts[0]:
        return value.parts[0], str(value)
    return str(value), str(value)


def t(template, *args):
    """A catalogue template; parameters are inserted verbatim (or, for a
    one-part UIText, translated)."""
    template = platform_wording(template)
    wire, english = zip(*(_argument(a) for a in args)) if args else ((), ())
    part = {"t": template}
    if wire:
        part["a"] = list(wire)
    return UIText(_filled(template, english), [part])


def verbatim(text):
    """Technical text (codes, request steps, diagnostics) shown untranslated."""
    return UIText(text, [{"v": text}])


def join(*pieces, sep=" "):
    parts, text = [], []
    for piece in pieces:
        if piece is None or piece == "":
            continue
        piece = piece if isinstance(piece, UIText) else t(piece)
        for index, part in enumerate(piece.parts):
            part = dict(part)
            if parts and index == 0:
                part["j"] = sep
            parts.append(part)
        text.append(str(piece))
    return UIText(sep.join(text), parts)


def wire_parts(message):
    """The parts to send with message, or None if it carries none or they do
    not reproduce it exactly (the interface then shows the message as before)."""
    parts = getattr(message, "parts", None)
    if not parts or len(parts) > MAX_TEXT_PARTS or render_english(parts) != str(message):
        return None
    return [dict(part) for part in parts]


def render_english(parts):
    out = []
    for part in parts:
        out.append(part.get("j", ""))
        if "v" in part:
            out.append(part["v"])
        else:
            args = [render_english([a]) if isinstance(a, dict) else a for a in part.get("a", [])]
            out.append(_filled(part["t"], args))
    return "".join(out)


# Release diagnostics carry only fixed categories and bounded numeric codes.
class ReleaseFailure(ValueError):
    # l10n: shown
    GUIDANCE = {
        "dns": "The server name could not be resolved. Check DNS and network connectivity.",
        "connection": "The network connection is unavailable or was interrupted. Reconnect and retry.",
        "timeout": "The request timed out. Try again on a stable connection.",
        "tls": "TLS failed. Check the Mac's date, macOS trust settings, or an intercepting proxy.",
        "redirect": "The download server redirected outside the authorized release location.",
        "size": "The release download exceeded the size limit.",
        "filesystem": "Could not write the release download. Check free disk space and permissions.",
        "missing": "The authorized release is unavailable (HTTP 404). Check whether the release asset is published.",
        "rate": "The server is rate limiting requests (HTTP 429). Wait and try again.",
        "server": "The server is temporarily unavailable. Try again later.",
        "denied": "The server rejected access. Check the provider or sign in again before retrying.",
        "response": "The download server returned an unexpected response.",
        "verification": "Signed release metadata is not yet available or could not be verified.",
        "unknown": "The network request failed.",
    }
    def __init__(self, stage, category, code=None):
        self.stage = stage if stage in ("discovery", "download") else "discovery"
        self.category = category if category in self.GUIDANCE else "unknown"
        self.code = code if type(code) is int and -100000 <= code <= 100000 else None
        super().__init__(self.GUIDANCE[self.category])

    @property
    def retryable(self):
        return self.category in ("dns", "connection", "timeout") or (self.category == "server" and self.code in (502, 503, 504))

    def display(self):
        diagnostic = "release/" + self.stage + "/" + self.category
        if self.code is not None:
            diagnostic += "/" + str(self.code)
        return join(t(self.GUIDANCE[self.category]), t("Diagnostics: {0}.", verbatim(diagnostic)))


class AppleFailure(ValueError):
    def __init__(self, stage, code, hint, trace=None, retry_after=None, *, repair_scheduled=False):
        self.repair_scheduled = repair_scheduled is True
        super().__init__("Apple operation failed")
        self.stage, self.code, self.hint = stage, code, hint
        self.trace = sanitized_trace(trace)
        self.retry_after = retry_after if isinstance(retry_after, str) and RETRY_AFTER_PATTERN.fullmatch(retry_after) else None

    def failed_request(self):
        """The failing request's operation and status, from the trace."""
        if not self.trace:
            return None, None
        last = self.trace.split(" > ")[-1].split(" ")
        return (last[0], int(last[1])) if len(last) > 1 and last[1].isdigit() else (None, None)

    def guidance(self):
        """What Apple's answer means for the person, or None. Nothing local
        was changed by a failed sign-in, so it never suggests a reset."""
        operation, status = self.failed_request()
        parts = []
        if operation and operation.startswith("reauth-srp") and " code-submission 200 " in f" {self.trace} ":
            parts.append(t("Your verification code was accepted, but Apple did not complete the final sign-in step. "
                           "Nothing on this Mac or your devices was changed. Sign in again later: "
                           "Apple may not ask for another code."))
        if self.retry_guidance():
            parts.append(self.retry_guidance())
        return join(*parts) if parts else None

    def retry_guidance(self):
        """Apple's requested wait, from Retry-After, or None."""
        if self.retry_after and self.retry_after.isdigit():
            seconds = int(self.retry_after)
            if seconds >= 120:
                return t("Apple asked to wait {0} minutes before trying again.", seconds // 60)
            return t("Apple asked to wait {0} seconds before trying again.", seconds)
        if self.retry_after:
            return t("Apple asked to wait until {0} before trying again.", self.retry_after)
        return None


class AppIDCapacityFailure(ValueError):
    def __init__(self, registered, reused, needed, available):
        counts = (registered, reused, needed, available)
        if not all(type(v) is int and 0 <= v <= 1000 for v in counts) or reused > registered or needed <= available:
            raise ValueError("Invalid App ID quota balance")
        self.registered, self.reused, self.needed, self.available = counts
        self.text = t("Apple reports {0} registered App IDs, {1} available slots. "
                      "This IPA requires {2} new App IDs ({3} reusable). "
                      "Insufficient App ID capacity. No certificate or App ID provisioning was started in this attempt. "
                      "Wait for IDs to expire or select another eligible Apple ID.", registered, available, needed, reused)
        super().__init__(str(self.text))


# l10n: shown (every string here must be a catalogue key; see audit-localisation.py)
APPLE_GUIDANCE = {
    "anisette preflight": "Authentication preparation failed. Check connectivity.",
    "Apple sign-in or verification": "Apple sign-in or verification failed. Check your account and verification method.",
    "Apple developer session": "Developer access failed. Sign in again and check your Personal Team.",
    "development certificate inventory": "Certificate inventory could not be read. Try again before changing certificates.",
    "Apple certificate submission or issuance lookup": "Certificate issuance could not be confirmed. Check certificate availability before retrying.",
    "Apple certificate replacement inventory": "No replacement certificate was selected or the eligible inventory could not be verified. No certificate was revoked.",
    "Apple certificate revocation": "Certificate revocation could not be confirmed. Check the selected certificate before retrying. No replacement request was sent.",
    "Apple replacement certificate issuance": "The selected certificate was revoked, but the replacement could not be confirmed. No further revocation was attempted.",
    "Apple device registration": "Device registration failed. Check Personal Team device eligibility.",
    "Apple App ID inventory": "Could not read the Personal Team App ID inventory. No new identifiers were requested during this check.",
    "Apple app identifier registration": "App ID registration failed. Check Personal Team availability and limits.",
    "Apple Personal Team profile": "Apple provisioning profile unavailable. Check team, device and certificate eligibility.",
}
# The engine's guidance when Apple accepted the code but the sign-in that
# follows found the service unavailable, even after its one continuation.
# macOS Keychain access (desktop.Keychain). Explained in Zag Loader before
# macOS shows its own dialog; shown as a Continue/Cancel confirmation.
# Windows stores credentials in Credential Manager and never shows these.
# l10n: shown (macOS only)
KEYCHAIN_EXPLAIN_PERMISSION = ("macOS will now ask whether Zag Loader may use its saved data in your Keychain. "
                               "This is expected once after an update. Enter your login keychain password "
                               "(usually your Mac password) and choose Always Allow.")
# l10n: shown (macOS only)
KEYCHAIN_EXPLAIN_LOCKED = ("Your login keychain is locked. macOS will now ask for your login keychain "
                           "password (usually your Mac password) to unlock it.")
# l10n: shown (macOS only)
KEYCHAIN_WAITING = "Waiting for your answer in the macOS Keychain dialog…"
# l10n: shown (macOS only)
KEYCHAIN_DENIED = "macOS did not allow Zag Loader to use its saved data in your Keychain. Nothing was changed."
# l10n: shown (macOS only)
KEYCHAIN_CANCELLED = "The Keychain request was cancelled. Nothing was changed."
# l10n: shown (macOS only)
KEYCHAIN_LOCKED = ("Your login keychain is still locked, so nothing was changed. "
                   "Unlock it in Keychain Access and try again.")
# l10n: shown (macOS only)
KEYCHAIN_NOT_REMOVED = ("The saved sign-in is still in your Keychain, so this Apple ID was not signed out. "
                        "Try again.")
# l10n: shown (macOS only)
# Shown while the engine waits to retry a developer-access request once.
# l10n: shown
SERVICE_RETRY_STATUS = ("Apple's developer service is temporarily unavailable. "
                        "Zag Loader is retrying automatically…")
CONTINUATION_GUIDANCE = ("Your verification code was accepted, but Apple's sign-in service is temporarily "
                         "unavailable. Please wait a few minutes and try signing in again.")
# l10n: shown
NETWORK_GUIDANCE = frozenset((
    "Apple returned an invalid authentication response. Please try again later.",
    "Apple requested authentication resynchronisation that this Loader cannot complete.",
    "Apple returned an incomplete or unsupported SRP challenge. Please try again later.",
    "The server rejected access. Check the provider or sign in again before retrying.",
    "The server is rate limiting requests. Wait and retry.",
    "The server is temporarily unavailable. Try again later.",
    "The server returned an unexpected HTTP response.",
    "The request timed out. Check connectivity and retry.",
    "TLS failed. Check the Mac's date, macOS trust settings, or an intercepting proxy.",
    "The server could not be reached. Check DNS, connectivity, and firewall settings.",
    "The network response could not be processed. Try again on a stable connection.",
))


# Engine modes that install: only they report a cancelled prompt as an installation.
INSTALLATION_MODES = ("install", "setup", "install-imported", "install-local-candidate")


class PromptCancelled(ValueError):
    """The person cancelled a prompt. The message names the running operation."""


def cancel_message(mode):
    """A cancelled prompt in this engine mode: installation wording only when installing."""
    return "Installation cancelled" if mode in INSTALLATION_MODES else "Operation cancelled"


# The Channel of this process (the app's private pipe); credential requests use it.
ACTIVE_CHANNEL = None
CREDENTIAL_REPLY_LIMIT = 4 * 1024 * 1024


def _credential_reply(wire):
    if not wire or len(wire) > CREDENTIAL_REPLY_LIMIT or not wire.endswith(b"\n"):
        raise ValueError("Zag Loader's credential relay was interrupted")
    try:
        reply = json.loads(wire)
    except (UnicodeError, ValueError) as error:
        raise ValueError("Invalid credential relay reply") from error
    if type(reply) is not dict or set(reply) != {"credential"} or type(reply["credential"]) is not dict:
        raise ValueError("Invalid credential relay reply")
    return reply["credential"]


def stdio_credential(request):
    """Credential request for a non-interactive helper run by the app (session status)."""
    wire = (json.dumps({"type": "credential", "request": request}, separators=(",", ":")) + "\n").encode("ascii")
    sys.stdout.buffer.write(wire)
    sys.stdout.buffer.flush()
    return _credential_reply(sys.stdin.buffer.readline(CREDENTIAL_REPLY_LIMIT + 1))


class Channel:
    def __init__(self, *, input_stream=None, event_stream=None, isolate_output=True):
        global ACTIVE_CHANNEL
        ACTIVE_CHANNEL = self
        self.input = sys.stdin.buffer if input_stream is None else input_stream
        # zag_loader sets "Operation cancelled" for sign-in, Sign Out, certificates and App IDs.
        self.cancelled = "Installation cancelled"
        self.events = event_stream
        self.fd = None
        if isolate_output:
            if input_stream is not None or event_stream is not None:
                raise ValueError("Injected streams cannot redirect process output")
            self.fd = os.dup(1)
            os.dup2(2, 1)
            sys.stdout = sys.stderr

    def send(self, payload):
        wire = (json.dumps(payload, separators=(",", ":"), ensure_ascii=True) + "\n").encode("ascii")
        if self.fd is None:
            if self.events is None:
                raise RuntimeError("No installer UI transport")
            self.events.write(wire)
            self.events.flush()
        else:
            view = memoryview(wire)
            while view:
                sent = os.write(self.fd, view)
                if sent <= 0:
                    raise BrokenPipeError("Graphical installer disconnected")
                view = view[sent:]

    def credential(self, request):
        """One credential broker request, relayed by the app (never shown or logged)."""
        self.send({"type": "credential", "request": request})
        return _credential_reply(self.input.readline(CREDENTIAL_REPLY_LIMIT + 1))

    def ask(self, message, *, secret=False, confirmation=None, action=None):
        if not isinstance(message, str) or not message or len(message) > 2048:
            raise ValueError("Invalid installer prompt")
        payload = {"type": "prompt", "message": str(message), "secure": bool(secret)}
        parts = wire_parts(message)
        if parts:
            payload["parts"] = parts
        if confirmation is not None:
            if secret or not isinstance(confirmation, str) or not confirmation or len(confirmation) > 256 or not (action in ("Install", "Upgrade", "Replace", "Continue", "Resume Setup", "Create Certificate", "Update", "Reinstall", "Request") or (action == "Remove extensions" and confirmation == "REMOVE EXTENSIONS") or (action == "Revoke Certificate" and confirmation == "REVOKE-CERTIFICATE")):
                raise ValueError("Invalid confirmation contract")
            payload.update(confirmation=confirmation, action=action)
        self.send(payload)
        wire = self.input.readline(MAX_REPLY + 1)
        if not wire or len(wire) > MAX_REPLY or not wire.endswith(b"\n"):
            raise ValueError("Graphical installer input was interrupted or oversized")
        try:
            reply = json.loads(wire)
        except (UnicodeError, ValueError) as error:
            raise ValueError("Invalid graphical installer reply") from error
        if type(reply) is not dict:
            raise ValueError("Invalid graphical installer reply")
        if reply == {"cancel": True}:
            raise PromptCancelled(self.cancelled)
        if set(reply) != {"value"} or type(reply["value"]) is not str or len(reply["value"]) > 2048:
            raise ValueError("Invalid graphical installer reply")
        if confirmation is not None and reply["value"] != confirmation:
            raise PromptCancelled(self.cancelled)
        return reply["value"]

    def session_account(self):
        value = self.ask("Apple ID session: ")
        try:
            fields = json.loads(value)
        except (ValueError, TypeError):
            raise ValueError("Invalid Apple ID session selection") from None
        if (type(fields) is not dict or set(fields) != {"email", "keep"}
                or type(fields["keep"]) is not bool or type(fields["email"]) is not str
                or not fields["email"].strip() or len(fields["email"]) > 320
                or not fields["email"].isascii()):
            raise ValueError("Invalid Apple ID session selection")
        return fields["email"].strip(), fields["keep"]

    def session_credentials(self):
        """Private combined credentials; an empty password requests session reuse."""
        value = self.ask("Apple ID session credentials: ", secret=True)
        try:
            fields = json.loads(value)
        except (ValueError, TypeError):
            raise ValueError("Invalid Apple ID session credentials") from None
        if (type(fields) is not dict or set(fields) != {"email", "password", "keep"}
                or type(fields["keep"]) is not bool or type(fields["email"]) is not str
                or not fields["email"].strip() or len(fields["email"]) > 320
                or not fields["email"].isascii() or type(fields["password"]) is not str
                or len(fields["password"]) > 1024):
            raise ValueError("Invalid Apple ID session credentials")
        return fields["email"].strip(), fields["password"] or None, fields["keep"]

    def credentials(self):
        # One bounded private-pipe reply; never emit credential contents.
        value = self.ask("Apple ID credentials: ", secret=True)
        try:
            fields = json.loads(value)
        except (ValueError, TypeError):
            raise ValueError("Invalid credential reply") from None
        if (type(fields) is not dict or set(fields) != {"email", "password"}
                or any(type(v) is not str for v in fields.values())
                or not fields["email"].strip() or not fields["password"]
                or len(fields["email"]) > 320 or len(fields["password"]) > 1024):
            raise ValueError("Invalid credential reply")
        return fields["email"].strip(), fields["password"]

    def certificate_diagnostic(self, phase, count, primary, pending):
        if (phase not in ("initial inventory", "after Apple refusal", "after accepted request")
                or type(count) is not int or not 0 <= count <= 64
                or type(primary) is not bool or type(pending) is not bool):
            raise ValueError("Invalid certificate diagnostics")
        self.send({"type": "certificate_diagnostic", "phase": phase, "count": count,
                   "primary": primary, "pending": pending})

    def setup_capabilities(self, signing_setup, account_transfer):
        if type(signing_setup) is not bool or type(account_transfer) is not bool:
            raise ValueError("Invalid iOS setup capability report")
        self.send({"type": "setup_capabilities", "signing_setup": signing_setup,
                   "account_transfer": signing_setup and account_transfer})

    def certificate_revoked(self):
        self.send({"type": "certificate_revoked"})

    def handoff_phase(self, phase):
        if phase not in ("delivering", "awaiting_app", "transferring_account",
                         "transferring_identity", "awaiting_confirmation", "awaiting_pairing",
                         "awaiting_replacement_approval", "replacing_identity",
                         "preparing_pairing", "awaiting_pairing_validation", "pairing_staged"):
            raise ValueError("Invalid signing setup phase")
        self.send({"type": "handoff_phase", "phase": phase})

    def auth_continuation(self, phase, **facts):
        """Post-verification continuation status for the UI (validated by desktop.py)."""
        if phase not in ("scheduled", "declined", "resuming", "outcome") or not set(facts) <= {"status", "delay", "retry_after", "outcome"}:
            raise ValueError("Invalid sign-in continuation")
        self.send({"type": "auth_continuation", "phase": phase, **facts})

    def keychain(self, phase):
        """The macOS Keychain dialog is open ("waiting") or answered ("finished")."""
        if phase not in ("waiting", "finished"):
            raise ValueError("Invalid Keychain status")
        self.send({"type": "keychain", "phase": phase})

    def service_retry(self, phase, **facts):
        """Bounded developer-access retry status for the UI (validated by desktop.py)."""
        if (phase not in ("scheduled", "declined", "resuming", "outcome")
                or not set(facts) <= {"operation", "status", "delay", "retry_after", "outcome"}):
            raise ValueError("Invalid developer-access retry")
        self.send({"type": "service_retry", "phase": phase, **facts})

    def progress(self, stage):
        if stage not in ("preflight", "authentication", "provisioning", "signing", "installation", "handoff"):
            raise ValueError("Invalid installer stage")
        self.send({"type": "progress", "stage": stage})

    def installation_progress(self, phase, percent):
        if phase not in ("transfer", "verification", "installing", "readback") or type(percent) is not int or not 0 <= percent <= 100:
            raise ValueError("Invalid native installation progress")
        self.send({"type": "progress", "stage": "installation", "phase": phase, "percent": percent})

    def error(self, message):
        """An error event: the English message, plus its catalogue parts."""
        payload = {"type": "error", "message": str(message)}
        parts = wire_parts(message)
        if parts:
            payload["parts"] = parts
        self.send(payload)

    def apple_failure(self, error):
        base = APPLE_GUIDANCE.get(error.stage, "Apple operation failed.") if isinstance(error.stage, str) else "Apple operation failed."
        if (error.stage == "Apple sign-in or verification" and type(error.code) is int and error.code == -29004
                and (not isinstance(error, AppleFailure) or error.failed_request()[0] in (None, "srp-init"))):
            # Apple gives no reason with this code. Describe only what is known:
            # it is refused at the first sign-in step, before the password is checked.
            base = ("Apple declined this sign-in at its first step, before checking the password. "
                    "Apple did not give Zag Loader a reason. Avoid repeated sign-in attempts.")
            if isinstance(error, AppleFailure) and error.repair_scheduled:
                base = ("Apple declined this sign-in at its first step, before checking the password. "
                        "Your saved authentication profile was preserved. A later sign-in can repair it automatically. "
                        "Avoid repeated sign-in attempts.")
        if error.stage == "Apple app identifier registration" and type(error.code) is int and error.code == 9120:
            base = ("Personal Team App ID limit reached. Apple allows up to 10 App IDs per 7 days. "
                    "Extensions need their own IDs. Some identifiers may already have been registered "
                    "during this attempt. Wait for IDs to expire before retrying with this team, "
                    "or choose another eligible Apple ID. No certificates or App IDs were automatically revoked.")
        if error.stage == "Apple certificate submission or issuance lookup" and type(error.code) is int and error.code == 7460:
            base = ("Apple refused another development certificate, possibly because the Personal Team has reached its certificate limit. "
                    "Reuse a matching existing certificate and private key, or use an eligible account with available capacity. "
                    "No certificate was revoked and no second issuance was attempted.")
        message = t(base)
        guidance = error.guidance() if isinstance(error, AppleFailure) else None
        if error.stage == "Apple sign-in or verification" and error.hint == CONTINUATION_GUIDANCE:
            # Replaces, not extends: the verification did not fail.
            retry = error.retry_guidance() if isinstance(error, AppleFailure) else None
            message = join(t(CONTINUATION_GUIDANCE), retry)
        elif guidance:
            message = join(message, guidance)
        elif isinstance(error.hint, str) and error.hint in NETWORK_GUIDANCE:
            message = join(message, t(error.hint))
        if type(error.code) is int and -(2**31) <= error.code < 2**31:
            message = join(message, t("(Apple code {0})", error.code))
        if sys.platform == "win32" and isinstance(error, AppleFailure) and error.trace:
            # Project only known operations and HTTP status. Never surface response text.
            steps = []
            for part in error.trace.split(" > "):
                match = re.fullmatch(r"(lookup|(?:reauth-)?srp-(?:init|complete)|verification-request|code-submission|apptokens|teams) ([1-5][0-9]{2})(?: \(.*\))?", part)
                if match:
                    steps.append(" ".join(match.groups()))
            if steps:
                if steps[-1] == "apptokens 200" and error.code == -80046:
                    message = t("Apple declined the developer application token (Apple code {0}). Team discovery has not started.", -80046)
                message = join(message, verbatim(" → ".join(steps[:24])), sep="\n")
        self.error(message)

    # l10n: shown
    COMPONENT_STAGES = {
        "Apple Development certificate requirement": "The signing certificate check",
        "Verify signed bundle and nested code": "Signature verification of the app and its nested code",
        "Verify Mach-O executable": "Signature verification",
        "codesign": "A code signature check",
        "openssl": "A certificate or profile check",
    }
    COMPONENT_PATH = re.compile(r"(?!/)(?!.*(?:^|/)\.\.(?:/|$))[A-Za-z0-9._ /-]{1,240}")
    COMPONENT_PHRASES = re.compile(
        r"CSSMERR_[A-Z0-9_]+|errSec[A-Za-z0-9_]+|In architecture: [a-zA-Z0-9_]+|"
        r"invalid requirement specification|No such file or directory|"
        r"code object is not signed at all|code or signature modified|"
        r"a sealed resource is missing or invalid|binary contains an invalid entitlements blob|"
        r"main executable failed strict validation|nested code is modified or invalid|"
        r"invalid signature \(code or signature have been modified\)|"
        r"unsealed contents present in the bundle root|"
        r"resource fork, Finder information, or similar detritus not allowed|"
        r"invalid Info\.plist \(plist or signature have been modified\)", re.IGNORECASE)

    @classmethod
    def component_message(cls, error):
        """Rebuilt only from validated fields; anything unexpected is dropped, never shown."""
        stage = cls.COMPONENT_STAGES.get(getattr(error, "stage", None), "A signed component check")
        component = getattr(error, "component", "")
        component = component if isinstance(component, str) and cls.COMPONENT_PATH.fullmatch(component) else ""
        code = getattr(error, "code", None)
        code = code if type(code) is int and -255 <= code <= 255 else None
        details = [d for d in getattr(error, "details", ()) if isinstance(d, str) and cls.COMPONENT_PHRASES.fullmatch(d)][:8]
        detail = verbatim("; ".join(details)) if details else t("no recognised detail")
        stage = t(stage)
        if component and code is not None:
            text = t("{0} failed for {1} (exit {2}): {3}.", stage, component, code, detail)
        elif component:
            text = t("{0} failed for {1}: {2}.", stage, component, detail)
        elif code is not None:
            text = t("{0} failed (exit {1}): {2}.", stage, code, detail)
        else:
            text = t("{0} failed: {1}.", stage, detail)
        return join(text, t("Nothing was installed. The signed copy was rejected before installation."))

    def component_failure(self, error):
        self.error(self.component_message(error))

    def app_id_capacity_failure(self, error):
        # Construct only from bounded numeric fields, never forward arbitrary error text.
        checked = AppIDCapacityFailure(error.registered, error.reused, error.needed, error.available)
        self.error(checked.text)

    def failure(self, message, *, error=None):
        # Exact local validation messages only; never infer Apple error codes
        # or display arbitrary authentication payloads in the main interface.
        # l10n: shown
        guidance = {
            # Anticipated pre-installation validation failures (1.2.2): say what was checked,
            # that the device was not changed, and what to do next.
            "Runtime App Group or isolated Keychain entitlement mismatch":
                "Zag Loader stopped before installing: the signed Zag Containers app did not match the entitlements "
                "Apple's provisioning profile granted (runtime App Group, isolated Keychain or memory). "
                "Your device was not changed. Try again; if this persists, install the Standard configuration.",
            "Signed entitlements exceed the profile":
                "Zag Loader stopped before installing: the signed app would use entitlements Apple's provisioning profile "
                "does not grant. Your device was not changed. Try again.",
            "Unexpected integrated Store component inventory":
                "This Zag Containers IPA contains unexpected components, so it was not installed. Use the official "
                "Containers IPA. Your device was not changed.",
            "Signed release is not newer than the installed build":
                "This Zag Store build is not newer than the one on your device, so it was not installed. Downgrades are "
                "blocked to protect your data. To install an older build, first remove Zag Store from the device.",
            "Local GUI candidates must be newer than the installed build":
                "This local Zag Store build is not newer than the one on your device, so it was not installed. Downgrades "
                "are blocked to protect your data. To install an older build, first remove Zag Store from the device.",
            "Local candidate SHA-256 does not match":
                "The signed IPA failed its checksum verification.",
            "Local candidate lacks the required Signing Setup capabilities":
                "This Zag Store IPA does not support installation with an Apple ID (Signing Setup). Use an official "
                "Zag Store 1.1.0 Beta 3 or newer IPA.",
            "The selected IPA is not the Containers configuration. Choose the matching file, or change Include Zag Containers.":
                "The selected IPA is not the Containers configuration. Choose the Containers IPA, or turn off Include Zag Containers.",
            "The selected IPA is not the Standard configuration. Choose the matching file, or change Include Zag Containers.":
                "The selected IPA is not the Standard configuration. Choose the Standard IPA, or turn on Include Zag Containers.",
            "Choose a valid Apple verification option or enter the current six-digit code":
                "Choose a verification method or enter the current six-digit code for an active challenge.",
            "Expected a six-digit Apple verification code":
                "Enter the six-digit verification code from Apple and try again.",
            "Authentication repair cannot be repeated in this operation": "Authentication repair is limited to one attempt per operation.",
            "Authentication repair is only available for a saved legacy profile": "This Apple ID does not have a legacy authentication profile to repair.",
            "Authentication repair was attempted recently. Wait before trying again.": "Authentication repair was attempted within the last 24 hours. Wait before trying again.",
            "A saved Apple ID session exists. Use the existing session or explicitly sign out first.": "A saved Apple ID session exists. Use the existing session or explicitly sign out first.",
            "Could not record authentication repair": "Could not record authentication repair. No replacement profile was requested.",
            "Could not verify the original authentication profile archive": "The original profile could not be archived. It remains active.",
            "Could not verify repaired authentication profile": "The replacement profile could not be verified in storage. The original profile was archived.",
            "Authentication profile changed during repair": "The profile changed during repair. No replacement was saved.",
            "Replacement authentication profile is not genuine": "The replacement profile could not be validated. The original remains active.",
            "Apple ID has only a paid Apple Developer Program team": PAID_TEAM_GUIDANCE,
            "Apple returned no matching Personal Team":
                "No matching Personal Team was found. Check the Apple ID and team used for this installation.",
            "Upgrade requires an active Apple certificate for the existing local signing key":
                "The original signing certificate is unavailable. Use the original Apple ID and Mac signing identity. No certificate was revoked.",
            "Previous certificate issuance is unresolved. Check Apple certificate inventory before retrying.":
                "An earlier certificate request has an uncertain outcome. Retry to reconcile the existing key with Apple's inventory. No new request was sent.",
            "PKCS#12 identity does not match an active certificate for this Apple ID and Personal Team":
                "This certificate and private key do not match an active development certificate for the authenticated Personal Team.",
            "Could not unlock the PKCS#12 certificate": "Could not unlock the certificate. Check its export password and format.",
            "Could not open the selected PKCS#12 certificate": "Could not open the selected certificate file.",
            "Invalid PKCS#12 certificate file": "The certificate file is invalid or too large.",
            "Select a PKCS#12 certificate file": "Select a .p12 or .pfx certificate file.",
            "Use a password-protected PKCS#12 certificate": "Export a password-protected PKCS#12 signing identity and enter its password.",
            "PKCS#12 must contain exactly one signing identity": "The file must contain exactly one signing identity.",
            "Certificate creation cancelled": "Certificate creation cancelled.",
            "Certificate replacement is unavailable for this installation": "Certificate replacement is unavailable for this installation. No certificate was revoked.",
            "A usable signing identity is already available": "A usable signing identity is already available. Try installation again without revoking a certificate.",
            "Replacement certificate serial does not match the certificate": "Apple certificate metadata did not match the certificate. No certificate was revoked.",
            "Another desktop installer session is active":
                "Close the other Zag Loader session before trying again.",
            "Installation cancelled": "Installation cancelled.",
            "Operation cancelled": "Operation cancelled",
            "Signing Setup cancelled": "Signing Setup cancelled.",
        }
        # Allow only fixed strings generated by local validation, never arbitrary exception text.
        # l10n: shown
        for local in (
            "Unsupported imported nested application layout", "Invalid imported extension metadata",
            "Imported extension identifier is not a child of the main app",
            "Invalid or duplicate imported extension identifier", "Invalid imported component list",
            "Invalid IPA source", "IPA exceeds staging limit", "Archive exceeds staging bounds",
            "Encrypted ZIP member", "Protected Zag Store identity", "Invalid bundle identifier",
            "IPA metadata changed after selection", "Invalid or unavailable version in device or release metadata",
            "Device iOS version is below the release minimum", "Release does not support the connected device family",
            "Imported destination already installed", "Unexpected imported components",
            "Existing application has no verified local signing receipt. Its data has been left untouched.",
            "Existing application signing receipt does not match the installed application or active account",
            "The installed application belongs to a different Apple ID or Personal Team",
            "Existing app signing identity was not locked",
            "The original signing certificate is not available; application data has been left untouched",
            "Imported application downgrade is not enabled",
            "Destination inventory changed. Installation cancelled.",
            "Signed imported identity mismatch", "Imported signed identity mismatch",
            "Signed imported component inventory changed", "Signed imported IPA changed after component verification",
            "Native signed IPA/device preflight failed without device writes",
            "Native developer installation failed; check USB and device inventory",
            "Imported installation readback failed", "Strict desktop Zsign signing failed",
            "Invalid Apple ID session selection", "Invalid Apple ID session account",
            "Invalid Apple ID session credentials", "Unexpected validated session",
            "Validated session does not match authenticated account", "Saved Apple ID session identity changed",
            "Apple ID authenticated, but the saved Keychain session could not be read back",
            "Apple ID authenticated, but the saved Keychain session is invalid",
            "Apple ID authenticated, but the saved Keychain session does not match",
            "Apple sign-in did not return a verified session result",
            "Apple authentication or inventory did not complete",
            "Account sign-in requires persistent-session UI support",
            "Could not read saved Apple ID session", "Keychain session write failed (exit 1)",
            "Invalid saved Apple ID session", "Invalid or expired saved Apple ID session",
            "Saved Apple ID session account mismatch", "Invalid saved Apple ID session identifier",
            "Invalid saved Apple ID session token format", "Invalid or expired saved Apple ID session lifetime",
            "Saved Apple ID session exceeds storage limit",
            "Invalid App ID inventory counts", "Invalid App ID quota maximum", "Invalid App ID quota balance",
            "Invalid App ID inventory", "Invalid App ID maximum", "Invalid App ID balance",
            "Invalid App ID inventory size", "Invalid App ID row", "Invalid or duplicate App ID",
            "Invalid App ID label", "Invalid App ID expiry", "Apple App ID inventory did not complete",
            "Read-only App ID inventory refused a provisioning event", "Apple returned no eligible Personal Team",
            "Desktop Apple provisioning did not complete",
            "Original signing receipt unavailable. In-place recovery is blocked.",
            "Installed signing receipt is unreadable",
            "Could not verify recovered signing identity", "Invalid original signing key recovery",
            "Signing identity recovery cancelled", "Could not recover the local signing identity",
            "Automatic authentication repair was already attempted for this profile. The original profile is preserved.",
            "Signing receipt changed during recovery", "Existing signing identity was not locked",
            "Local GUI candidates must be newer than the installed build",
            "Destination inventory changed before provisioning",
            "The trusted USB device changed",
            "Team selection cancelled",
            "Upgrade cancelled",
            "Apple provisioning cancelled",
            "Unknown desktop provisioning event",
            "Unexpected saved session request",
            "Unexpected saved session rejection",
            "Missing authenticated signing identity",
            "Missing authenticated Apple account ID",
            "Missing anisette account scope",
            "Local anisette is not configured",
            "TypeError", "KeyError", "OSError", "BadZipFile", "InvalidFileException",
        ):
            guidance.setdefault(local, local if local.endswith(".") else local + ".")  # keep a fuller explanation above
        if sys.platform == "win32":
            # l10n: shown
            guidance.update({
                "Invalid signing recovery request": "Could not verify the original signing identity. Use the same Apple ID and team, connect over USB, and prepare a fresh transfer in Zag Store. No app was removed.",
                "Apple root certificate missing": "Apple trust certificate missing. Reinstall Zag Loader.",
                "Apple root certificate integrity failure": "Apple trust certificate damaged. Reinstall Zag Loader.",
                "Apple ADI TLS verification failed": "Apple provisioning could not verify gsa.apple.com. Check the date and network.",
                "Apple ADI connection failed": "Could not reach Apple for local provisioning. Check your connection.",
                "Original signing receipt unavailable. In-place recovery is blocked.":
                    "The original signing receipt is missing on this PC. Connect over USB to verify a transfer, or use the computer that installed Zag Store. Importing a certificate alone cannot prove which key signed this copy. Your app and data are unchanged.",
                "Export passwords must match and contain at least eight bytes": "Use matching export passwords of at least eight bytes.",
                "Previous certificate issuance is unresolved. Check Apple certificate inventory before retrying.":
                    "Apple has not confirmed the earlier request. Open Certificates to check before retrying.",
            })
            adi = re.fullmatch(r"Apple ADI failed with status (\d{1,6}) after (\d{1,3}) Apple requests\.", message)
            if adi:
                guidance[message] = t("Apple ADI failed with status {0} after {1} Apple requests.", *adi.groups())
        if sys.platform == "darwin":
            guidance.update({
                "Invalid signing recovery request": "Could not verify the original signing identity. Use the same Apple ID and team, connect over USB, and prepare a fresh transfer in Zag Store. No app was removed.",
                "Original signing receipt unavailable. In-place recovery is blocked.": "No matching local installation record could be recovered. Use the Mac that originally installed Zag Store, or restore its original signing receipt. Your app and data are unchanged.",
            })
            # macOS Keychain outcomes (desktop.Keychain): already precise, shown as they are.
            for local in (KEYCHAIN_DENIED, KEYCHAIN_CANCELLED, KEYCHAIN_LOCKED, KEYCHAIN_NOT_REMOVED):
                guidance.setdefault(local, local)
        if isinstance(error, ReleaseFailure):
            self.error(error.display())
            return
        detail = guidance.get(message)
        detail = None if detail is None else (detail if isinstance(detail, UIText) else t(detail))

        if detail is None:
            detail = t("Unexpected Zag Loader engine failure.")
            if error is None:
                detail = join(detail, t("Diagnostics: no exception context available."))

        if error is not None:
            import os
            known_files = {
                "zag_loader.py", "desktop.py", "ui_protocol.py",
                "handoff.py", "releases.py", "native_preflight.py",
                "ipa_preview.py", "zag-personal-ota.py", "auth_history.py",
            }

            category = type(error).__name__
            allowed_categories = {
                "ValueError", "TypeError", "KeyError",
                "OSError", "PermissionError", "FileNotFoundError",
                "EOFError", "TimeoutExpired", "CalledProcessError",
                "JSONDecodeError", "UnicodeDecodeError",
                "BadZipFile", "RuntimeError", "KeychainUnavailable", "PromptCancelled",
            }
            if category not in allowed_categories:
                category = "EngineError"

            locations = []
            tb = error.__traceback__

            while tb is not None:
                filename = os.path.basename(
                    tb.tb_frame.f_code.co_filename
                )
                if filename in known_files:
                    locations.append(
                        f"{filename}:{tb.tb_lineno}"
                    )
                tb = tb.tb_next

            where = category + (" at " + " → ".join(locations[-4:]) if locations else "")
            detail = join(detail, t("Diagnostics: {0}.", verbatim(where)))

        self.error(detail)

    def confirm(self, message, expected, action):
        return self.ask(message, confirmation=expected, action=action)


def native_chunks(stream, deadline, command, timeout):
    if os.name != "nt":
        with selectors.DefaultSelector() as selector:
            selector.register(stream, selectors.EVENT_READ)
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not selector.select(remaining):
                    raise subprocess.TimeoutExpired(command, timeout)
                data = os.read(stream.fileno(), 4096)
                if not data:
                    return
                yield data
    else:
        # Windows selectors only support sockets. Keep the pipe reader bounded
        # and let the caller terminate the child on timeout or cancellation.
        import queue
        import threading

        chunks = queue.Queue(maxsize=4)
        stopped = threading.Event()

        def read():
            while not stopped.is_set():
                try:
                    data = os.read(stream.fileno(), 4096)
                except OSError as error:
                    data = error
                while not stopped.is_set():
                    try:
                        chunks.put(data, timeout=0.1)
                        break
                    except queue.Full:
                        continue
                if not data or isinstance(data, OSError):
                    return

        threading.Thread(target=read, daemon=True).start()
        try:
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise subprocess.TimeoutExpired(command, timeout)
                try:
                    data = chunks.get(timeout=remaining)
                except queue.Empty:
                    raise subprocess.TimeoutExpired(command, timeout) from None
                if isinstance(data, OSError):
                    raise data
                if not data:
                    return
                yield data
        finally:
            stopped.set()


def run_native_install(command, callback, *, timeout=1800):
    """Read bounded structured native events without exposing native logs or changing CLI output."""
    environment = dict(os.environ, ZAG_NATIVE_PROGRESS="1")
    deadline = time.monotonic() + timeout
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=environment) as child:
        try:
            pending = bytearray()
            received = 0
            final = None
            phases = ("transfer", "verification", "installing", "readback")
            previous = (-1, -1)
            for data in native_chunks(child.stdout, deadline, command, timeout):
                received += len(data)
                if received > 256 * 1024:
                    raise ValueError("Native installation response is oversized")
                pending.extend(data)
                while b"\n" in pending:
                    line, _, rest = pending.partition(b"\n")
                    pending = bytearray(rest)
                    if not line or len(line) > 4096 or final is not None:
                        raise ValueError("Invalid native installation response")
                    try:
                        item = json.loads(line)
                    except (ValueError, UnicodeError):
                        raise ValueError("Invalid native installation response") from None
                    if type(item) is not dict:
                        raise ValueError("Invalid native installation response")
                    if set(item) == {"native_progress", "percent"}:
                        phase, percent = item["native_progress"], item["percent"]
                        if phase not in phases or type(percent) is not int or not 0 <= percent <= 100:
                            raise ValueError("Invalid native installation progress")
                        position = (phases.index(phase), percent)
                        if position > previous:
                            callback(phase, percent)
                            previous = position
                    else:
                        final = bytes(line)
                if len(pending) > 4096:
                    raise ValueError("Native installation response is oversized")
            if pending:
                raise ValueError("Incomplete native installation response")
            code = child.wait(timeout=max(0.001, deadline - time.monotonic()))
            return subprocess.CompletedProcess(command, code, final or b"", b"")
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
