# libplist 2.8.0 in Zag Loader 1.2.1 (6) for Windows

Zag Loader for Windows includes `helpers\apple_auth_client.dll`, which statically links **libplist 2.8.0**. libplist is licensed under the GNU Lesser General Public License, version 2.1 or later (`COPYING.LESSER`). Its tools are under the GNU General Public License (`COPYING`), but no libplist tool is distributed. libplist also contains MIT-licensed code (`src/jsmn.h`, `src/time64.c`), whose notices are included in the upstream archive.

This archive contains everything you need to change libplist and relink `apple_auth_client.dll` against your version, as section 6 of the LGPL allows.

| Shipped file | SHA-256 |
| --- | --- |
| `helpers\apple_auth_client.dll` | `d3e03bf29a3ef7bc50db718c9e4ac82057db5361b8aace9a00b946a730e196b2` |

## Contents

| Path | What it is |
| --- | --- |
| `upstream/libplist-2.8.0.tar.gz` | The exact libplist source, unmodified: `https://github.com/libimobiledevice/libplist/archive/2.8.0.tar.gz`. Its SHA-512 matches the hash pinned by the vcpkg port. |
| `vcpkg-ports/libplist/` | The vcpkg port used for the build, from vcpkg [`0c2a9ace`](https://github.com/microsoft/vcpkg/tree/0c2a9ace1964b818b15f7ae50ba1c42404918a7b/ports/libplist). |
| `vcpkg-ports/mbedtls`, `nlohmann-json`, `vcpkg-cmake`, `vcpkg-cmake-config` | The other ports that the build uses, at the same vcpkg revision. |
| `upstream/apple-auth-98c862f7….tar.gz` | The source of `apple_auth_client.dll` (MIT, © yummy1gay): [`apple-auth/apple-auth@98c862f7`](https://github.com/apple-auth/apple-auth/tree/98c862f7bebc8283a9b87f1578e703f0765dc81d). |
| `build-apple_auth_client.ps1` | Rebuilds the DLL exactly as the release build did, optionally against your libplist source. |
| `COPYING.LESSER`, `COPYING` | The libplist licence texts. |

## Modifications to libplist

Zag Loader makes no changes to libplist. The vcpkg port applies only these build changes:

1. `vcpkg-ports/libplist/001_fix_static_build.patch`.
2. It replaces the upstream build files with `vcpkg-ports/libplist/CMakeLists.txt`.
3. In the installed `plist/plist.h`, it changes `#ifdef LIBPLIST_STATIC` to `#if 1` for a static build (`portfile.cmake`).

## Build settings

These are the settings of the release build, as set in the Windows validation workflow at the corresponding source revision:

- vcpkg triplet `x64-windows-static-md`, in manifest mode with apple-auth's `vcpkg.json` (builtin-baseline `0c2a9ace`);
- `-DBUILD_SHARED_LIBS=ON -DAPPLE_AUTH_WITH_CURL=OFF -DAPPLE_AUTH_BUILD_EXAMPLES=OFF`;
- Visual Studio 17 2022, x64, Release.

Compiler and timestamp differences mean a rebuild is functionally equivalent to the shipped file, not byte-identical.

## Relink with a modified libplist

1. Change your copy of the libplist 2.8.0 source.
2. Run `.\build-apple_auth_client.ps1 -LibplistSource <your source folder>`.
3. Quit Zag Loader. Replace `helpers\apple_auth_client.dll` with `out\bin\apple_auth_client.dll`. Zag Loader does not pin this file's checksum, so it loads your version.

Installing a Zag Loader update replaces your DLL. Repeat step 3 afterwards.

## Source of the rest of Zag Loader

Zag Loader is licensed under GPL-3.0. Its complete corresponding source for this release is at [zagstore/ZagStore](https://github.com/zagstore/ZagStore), at the revision named in the release notes.
