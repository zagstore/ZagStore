"""Windows adapter for the shared private account engine."""

from contextlib import contextmanager
import os
from pathlib import Path


class WindowsAccountHelpers:
    def __init__(self, directory):
        if not directory.is_absolute() or not directory.is_dir():
            raise ValueError("Choose an absolute Windows helper package directory")
        self.directory = directory.resolve(strict=True)

    def executable(self, name, *, optional=False):
        helper = self.directory / name
        if optional and not helper.exists() and not helper.is_symlink():
            return None
        if helper.is_symlink() or not helper.is_file():
            raise ValueError(f"Missing Windows helper: {name}")
        return helper

    def openssl_tool(self):
        return self.executable("openssl.exe")

    def signer_tools(self, _repo):
        return self.executable("zag-desktop-signer.exe"), self.openssl_tool()

    def installer_tools(self, _repo, native):
        if not native:
            raise ValueError("Windows account operations require local Anisette")
        return (self.executable("zag_desktop.exe"),
                self.executable("zag-desktop-signer.exe", optional=True),
                self.executable("openssl.exe", optional=True),
                self.executable("apple_auth_client.dll"))


@contextmanager
def locked_accounts(directory):
    import msvcrt

    helpers = WindowsAccountHelpers(directory)
    local = Path(os.environ["LOCALAPPDATA"]) / "Zag Loader"
    local.mkdir(parents=True, exist_ok=True)
    with (local / "account-operation.lock").open("a+b") as stream:
        stream.seek(0)
        try:
            msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1)
        except OSError as error:
            raise ValueError("Another Zag Loader account operation is active") from error
        yield helpers
