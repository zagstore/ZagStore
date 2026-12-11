"""Windows file opening for private engine inputs."""

import ctypes
from ctypes import wintypes
import msvcrt
import os
import stat


def open_regular_input(path):
    kernel = ctypes.WinDLL("kernel32", use_last_error=True, winmode=0x800)
    create = kernel.CreateFileW
    create.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
                       ctypes.c_void_p, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
    create.restype = wintypes.HANDLE
    close = kernel.CloseHandle
    close.argtypes = [wintypes.HANDLE]
    close.restype = wintypes.BOOL
    info_flags = kernel.GetFileInformationByHandleEx
    info_flags.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
    info_flags.restype = wintypes.BOOL
    kind = kernel.GetFileType
    kind.argtypes = [wintypes.HANDLE]
    kind.restype = wintypes.DWORD
    handle = create(os.fspath(path), 0x80000000, 1, None, 3, 0x00200000, None)
    if handle == ctypes.c_void_p(-1).value:
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        # FILE_ATTRIBUTE_TAG_INFO, queried on the opened file itself.
        flags = (wintypes.DWORD * 2)()
        if not info_flags(handle, 9, flags, ctypes.sizeof(flags)):
            raise ctypes.WinError(ctypes.get_last_error())
        if kind(handle) != 1 or flags[0] & (stat.FILE_ATTRIBUTE_REPARSE_POINT | stat.FILE_ATTRIBUTE_DIRECTORY):
            raise ValueError("Expected a regular file")
        descriptor = msvcrt.open_osfhandle(handle, os.O_RDONLY | os.O_BINARY)
    except BaseException:
        close(handle)
        raise
    try:
        return os.fdopen(descriptor, "rb")
    except BaseException:
        os.close(descriptor)
        raise
