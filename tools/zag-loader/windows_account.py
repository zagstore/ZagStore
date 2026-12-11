"""Windows adapter for the shared private account engine."""

from contextlib import contextmanager
import os
from pathlib import Path


class WindowsAccountHelpers:
    def __init__(self, directory):
        if not directory.is_absolute() or not directory.is_dir():
            raise ValueError("Choose an absolute Windows helper package directory")
        self.directory = directory.resolve(strict=True)

    def installer_tools(self, _repo, native):
        if not native:
            raise ValueError("Windows account operations require local Anisette")
        auth = self.directory / "zag_desktop.exe"
        anisette = self.directory / "apple_auth_client.dll"
        for helper in (auth, anisette):
            if helper.is_symlink() or not helper.is_file():
                raise ValueError(f"Missing Windows account helper: {helper.name}")
        # Read-only inventory and sign-in have no signer or OpenSSL dependency.
        return auth, None, None, anisette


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
