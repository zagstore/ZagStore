"""Public release identity: classification is separate from distribution channel.

A release is classified Stable or Beta by what it is. A channel is the signed
manifest that delivers it. Stable releases may be delivered through both the
stable and the beta channel (Beta subscribers receive stable releases too);
Beta releases only through the beta channel, so Stable subscribers never
receive a beta.

Every public name is derived here, so the release tool, the activation
script and the official source agree:

    Stable 1.0.1 (build 10)      tag v1.0.1          asset ZagStore-1.0.1.ipa
    Beta 9 of 1.0.0 (90010)      tag v1.0.0-beta.9   asset ZagStore-1.0.0-beta.9.ipa

The beta number is the public ordinal in the tag. It equals the build for
Betas 5 to 8 and differs for Beta 9 (build 90010), so it is never derived
from the build. Standard library only: the server tools run with python3 -I.
"""
import re
from dataclasses import dataclass

STABLE = "stable"
BETA = "beta"
CLASSIFICATIONS = (STABLE, BETA)
CHANNELS = ("stable", "beta", "nightly")
DOWNLOAD_PREFIXES = (
    "https://github.com/zagorskey/zag-store-releases/releases/download/",
    "https://github.com/zagstore/zag-store-releases/releases/download/",
)
VERSION = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
NUMBER = re.compile(r"[1-9][0-9]*")


class IdentityError(ValueError):
    pass


def _require(ok, message):
    if not ok:
        raise IdentityError(message)


@dataclass(frozen=True)
class ReleaseIdentity:
    version: str
    build: str
    classification: str
    beta: int | None = None

    def __post_init__(self):
        _require(isinstance(self.version, str) and VERSION.fullmatch(self.version), "Invalid version")
        _require(isinstance(self.build, str) and NUMBER.fullmatch(self.build), "Invalid build")
        _require(self.classification in CLASSIFICATIONS, "Invalid classification")
        if self.classification == BETA:
            _require(type(self.beta) is int and self.beta > 0, "A beta release needs its beta number")
        else:
            _require(self.beta is None, "A stable release has no beta number")

    @property
    def is_stable(self):
        return self.classification == STABLE

    @property
    def tag(self):
        return f"v{self.version}" if self.is_stable else f"v{self.version}-beta.{self.beta}"

    @property
    def asset(self):
        return f"ZagStore-{self.version}.ipa" if self.is_stable else f"ZagStore-{self.version}-beta.{self.beta}.ipa"

    @property
    def prerelease(self):
        return not self.is_stable

    @property
    def label(self):
        """As the website, the source and the release title name it."""
        return f"Zag Store {self.version}" if self.is_stable else f"Zag Store {self.version} Beta {self.beta}"

    @property
    def marketing_version(self):
        return self.version if self.is_stable else f"{self.version} Beta {self.beta}"

    @property
    def title(self):
        """GitHub release title (Beta 9 was "Zag Store 1.0.0 - Beta 9")."""
        return self.label if self.is_stable else f"Zag Store {self.version} - Beta {self.beta}"

    def download_url(self, owner="zagorskey"):
        _require(owner in ("zagorskey", "zagstore"), "Unexpected repository owner")
        return f"https://github.com/{owner}/zag-store-releases/releases/download/{self.tag}/{self.asset}"

    def deliverable_on(self, channel):
        """Stable subscribers receive only stable releases."""
        _require(channel in CHANNELS, "Unknown channel")
        if channel == "stable":
            return self.is_stable
        if channel == "beta":
            return True
        return False

    def order(self):
        """The order installed apps use: marketing version, then build."""
        return tuple(map(int, self.version.split("."))), int(self.build)


def from_download_url(version, build, url):
    """Classify a published asset from its signed URL. Only the two public
    naming forms for this exact version are accepted."""
    _require(isinstance(url, str) and any(url.startswith(p) for p in DOWNLOAD_PREFIXES), "Unexpected download location")
    rest = next(url[len(p):] for p in DOWNLOAD_PREFIXES if url.startswith(p))
    parts = rest.split("/")
    _require(len(parts) == 2, "Unexpected download path")
    tag, asset = parts
    version = str(version)
    if tag == f"v{version}":
        identity = ReleaseIdentity(version, str(build), STABLE)
    else:
        match = re.fullmatch(re.escape(f"v{version}-beta.") + r"([1-9][0-9]*)", tag)
        _require(match is not None, "Download tag does not name this version")
        identity = ReleaseIdentity(version, str(build), BETA, int(match.group(1)))
    _require(asset == identity.asset, "Download asset does not match its tag")
    return identity


def from_ipa_info(info, beta=None):
    """The identity an IPA declares (ZagReleaseChannel), with the beta number
    supplied for a beta build."""
    classification = info.get("ZagReleaseChannel")
    _require(classification in CLASSIFICATIONS, "IPA does not declare a release classification")
    return ReleaseIdentity(str(info.get("CFBundleShortVersionString", "")), str(info.get("CFBundleVersion", "")),
                           classification, beta if classification == BETA else None)
