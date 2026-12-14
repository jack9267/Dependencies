# CLAUDE.md

Rules and findings for the Dependencies repo (the vendored third-party libraries). Follow these exactly.

## Building and what consumers see

- **The Windows build is JBuild (premake)**: `premake5.lua` is the build, generated with `pwsh -NoProfile
  -ExecutionPolicy Bypass -File jbuild\JBuild.ps1 -BuildSystem premake -VisualStudio 2022 -TargetOs winxp` into
  `.jbuild\Dependencies.sln`. Libraries land in `Lib\<arch>\v143_static\<Config>`; the `headers` project copies
  each library's headers into `include\` (generated, gitignored). `xcopy /D` only adds and overwrites, so when a
  library drops headers, delete its folder under `include\` before building `headers` again.
- **Consumers do not link this repo.** Galactic, ModLauncher, GTAC and the rest take `$(jdependencies_home)`,
  which is the INSTALLED copy, `C:\Program Files (x86)\Jack's Mini Network\Dependencies` (`Archive.bat` packs
  `include` and `Lib` into `Dependencies.7z`; `Installer\Installer.nsi` unpacks it there and sets the variable).
  Building here changes nothing for them until that is reinstalled. To try a change in a consumer first, set
  `$env:jdependencies_home` to this repo for that one MSBuild process (MSBuild reads it as a property), and
  build the consumer the normal way afterwards so its objects match the installed copy again.
- **MSBuild does not recompile a consumer's source when a header under `$(jdependencies_home)\include`
  changes** - it does not track them. After changing a library's headers, touch the consumer files that
  include them (`(Get-Item <file>).LastWriteTime = Get-Date`) and confirm their names appear in the build
  output.

## FreeBSD (`make TARGET=freebsd`)

- **Built like Linux** (2026-11-05): the core set with no `systems` list, from premake's `bsd` fragment
  (`.jbuild/make/bsd.mk`), into `Lib/freebsd/<Config>`. No GUI libraries, and no SDL, LibreSSL or curl: OpenSSL
  is FreeBSD's base system's, curl and SDL2 its packages (`pkg install curl sdl2`), which jbuild's
  `dependencies.mk` finds under `/usr/local`. On FreeBSD run `gmake` (FreeBSD's make is not GNU make); from Linux,
  `make TARGET=freebsd FREEBSD_SYSROOT=<FreeBSD 14 base.txz unpacked> -j2 release debug` (jbuild's CLAUDE.md).
- **One source fix, since dropped**: mongoose 7.1's `mongoose.h` was made to include `<netinet/in.h>` itself.
  glibc's `<arpa/inet.h>` brings it in; FreeBSD's does not (POSIX doesn't require it), so `sockaddr_in` and
  `IPPROTO_TCP` were unknown. 7.23 (2026-11-10) includes it the same way, so it is stock now. Everything else
  compiled as it is.
- **Built against a real FreeBSD 14.5 sysroot and used** (2026-11-05): every library cross-compiled from Linux,
  Release and Debug, then linked into Galactic's UnitTests and tools and a server program, which ran on FreeBSD
  14.5 in QEMU with every test passing (the sysroot and the VM: jbuild's and Galactic's CLAUDE.md). Not tried: a
  build on FreeBSD itself (`gmake -j4 release debug`).

## mongoose 7 (`Projects/mongoose7`)

- **7.24** (2026-12-09, from 7.23; 7.1 before that): `mongoose.c`/`mongoose.h` from the `7.24` tag, unchanged but
  for CRLF and one line (below). Galactic's web code is on it (since 2026-11-10); GalacticTools and RemoteDeck still
  link `mongoose6_static`. Its
  `mg_http_serve_file` reads through `struct mg_fs` (stat, open, read, seek, close), answers `If-None-Match` with
  304 and one `Range` with 206/416, and keeps the connection open; it sends no `Last-Modified`. Built Win32/x64,
  Debug/Release, with no warnings; the Debug library imports only what XP has (sockets with `select`,
  `GetTickCount`, `FindFirstFileW`...; checked again for 7.24). Not built off Windows yet. `_WIN32_WINNT` is not
  defined for it, so `mongoose.h` sets 0x0600 - harmless today (nothing Vista-only is called), but check the imports
  again after an update.
- **7.24 lists no folder unless asked**: `MG_ENABLE_DIRLIST` is gone for `mg_http_serve_opts::enable_dir_listing`
  (with `enable_delete` and `enable_upload` beside it, all off in options zeroed with `= {}`). 7.23 listed folders on
  Windows and Unix (its `MG_ENABLE_DIRLIST` was 1 there), so a folder under Galactic's `htdocs` (`CHttpServer` with
  no resource manager) is now a 403, not a listing. 7.24 also replaced `mg_http_start_*` with `mg_http_stream_body`;
  nothing used either.
- **TLS is its OpenSSL backend on our LibreSSL** (`MG_TLS=MG_TLS_OPENSSL`, LibreSSL's headers on every target; FreeBSD
  took its base OpenSSL until 2026-12-12). A program linking `mongoose7_static` links `ssl_static` and `crypto_static`
  too - no `bcrypt`, as YY-Thunks gives LibreSSL its `BCryptGenRandom` (see LibreSSL below). Consumers need no define: `mongoose.h` declares the same for any backend.
  **The one patch**: `BIO_set_init(bio, 1)` after mongoose makes its BIO in `mg_tls_init`. OpenSSL's `BIO_new`
  marks a BIO whose method has no `create` initialised; LibreSSL's doesn't, so every read failed with
  `BIO_R_UNINITIALIZED` ("tls hs: rc -1") and no handshake ever finished. Keep it across an update (7.24's
  `mg_tls_init` makes its BIO the same way). Seen working (7.24, 2026-12-09, a test program, x86 and x64, Debug and
  Release): HTTP (a whole file, a range as 206, `If-None-Match` as 304, a folder as 403), WebSocket echo (text, and a
  200 KB binary message), and HTTPS and `wss://` with the client checking a self-signed certificate as its CA - and
  refusing it for another host name.
- **No compression**: it links no zlib/zstd. `mg_http_serve_file` only sends `<file>.gz` beside a file, when one is
  there and the client takes gzip; WebSockets have no `permessage-deflate`.

## LibreSSL (`Projects/libressl`)

- **4.4.1** (2026-11-13; 4.4.0 on 2026-11-02, from 2.7.5). `src` is the release tarball with one patch. 2.7.5
  carried another, an XP fallback for `pthread_once` in `include/compat/pthread.h`; it is gone (see YY-Thunks below).
- **The patch: `OPENSSL_cleanup` frees LibreSSL's locks** (2026-12-14, marked `Dependencies:`). On Windows each of
  the 41 locks in `crypto/compat/crypto_lock_win.c` (Windows builds that file, not `crypto_lock.c`) allocates its
  `CRITICAL_SECTION` when first taken, as does the issuer cache's mutex (`compat/pthread.h`), and nothing freed them, so
  a debug CRT reported them as leaks at exit (a server or launcher showed "Detected memory leaks!"). `OPENSSL_cleanup`
  now calls `crypto_lock_cleanup` last (`crypto_lock_win.c`; a no-op in `crypto_lock.c`, where a static mutex
  allocates nothing), and `x509_issuer_cache_free`, which only it calls, destroys its mutex on Windows. A lock taken
  after that allocates again. Only `OPENSSL_cleanup` frees LibreSSL's state - its issuer cache, ex_data classes and
  error strings too; `EVP_cleanup`, `CRYPTO_cleanup_all_ex_data` and the rest are empty - so a program must call it
  (Galactic's `ossl_cleanup` does). Seen on Windows: a server making an HTTPS request, and GTAC's launcher, exit with
  nothing reported. Take the patch over when updating LibreSSL.
- **Checking a release**: ftp.openbsd.org's `SHA256` is signed (`SHA256.asc`, and each tarball's `.asc`) by Brent
  Cook's key, `libressl.asc` beside them. 4.4.1 fixed an out-of-bounds read in TLS 1.2 renegotiation and peers
  sending more than 32 signature algorithms - three `ssl/*.c` files, `cert.pem`, no source-list change. Built x86
  and x64, Debug and Release, with curl and mongoose7; both DLLs' imports and exports were 4.4.0's. Tested with a
  client and server over a BIO pair and a certificate made in memory: TLS 1.3, and TLS 1.2 renegotiated by the
  client, the certificate verified. A test including `<windows.h>` before `<openssl/x509v3.h>` needs
  `WIN32_LEAN_AND_MEAN`: `<wincrypt.h>`'s `X509_*` macros break it.
- **The source lists in `premake5.lua` are LibreSSL's own CMake lists**: `CRYPTO_SRC` from
  `src/crypto/CMakeLists.txt`, `SSL_SRC` and `BS_SRC` from `src/ssl/CMakeLists.txt`, and the compat files that
  CMake's checks choose for our defines. After an update, take them again from there rather than globbing:
  - The static ssl library must NOT contain `ssl/bs_*.c`. crypto has its own copies (`crypto/bytestring`), and
    linking both static libraries would clash. Only the ssl DLL builds them, with the compat files, because the
    crypto DLL exports neither.
  - Each library's `hidden/` include folder must come before `include/`: it holds the library's own copies of
    the public headers.
  - `OPENSSL_NO_ASM` everywhere, so the architecture folder (`crypto/arch/<arch>`, `crypto/bn/arch/<arch>`)
    only has to compile; the generic `arm` one is used for every target. The Apple Make build compiles all its
    architectures in one clang call, so a per-architecture folder could not be used there anyway.
- **Windows: `_WIN32_WINNT` is Vista's, as LibreSSL asks.** It uses three Vista functions -
  `InitOnceExecuteOnce`, `BCryptGenRandom`, `inet_pton` - and YY-Thunks (linked into every XP-targeting
  program and DLL) defines their `__imp_` symbols, with XP fallbacks (keyed events, `RtlGenRandom`, a hand
  parser). Checked with `dumpbin /imports`: no `bcrypt.dll` and none of the three in the DLLs or in GTAC's
  launcher and client. A target without YY-Thunks (ARM64) needs `bcrypt` linked; the shared jbuild list does
  not have it yet.
- **LibreSSL's object numbers are not OpenSSL's**: `NID_ED25519` is 952 here, 1087 in OpenSSL. Code that
  uses the names is fine; a hard-coded number (an FFI binding, a test) is not.
- **4.x keeps structures private that 2.7.5 exposed**, `ASN1_OBJECT` among them. Use the accessors
  (`OBJ_cmp`, `ASN1_STRING_get0_data`, ...). ModLauncher's `CodeSigning.cpp` was the one caller reaching inside.
- `Projects/libressl/CMakeLists.txt` is the old CMake build's hand-written wrapper for 2.7.5 and no longer
  matches the source; JBuild does not use it.

## curl (`Projects/curl`)

- **8.23.0, stock** (2026-11-02, from 8.12.1, once LibreSSL was updated). curl dropped Windows XP in 8.19.0:
  it refuses to build for less than Vista (`_WIN32_WINNT` 0x0600), and calls `BCryptGenRandom` and
  `if_nametoindex` itself. Built for Vista, with YY-Thunks covering those on XP builds; `YY.Depends.Analyzer
  <file> /Target:5.1.2600` (in the YY-Thunks folder; it writes `<file>.md` beside itself) reports no Windows
  import missing on XP in the curl DLL or in GTAC's client and launcher. 8.18.0 is the last release that
  still supports XP itself.
- **Windows builds from `Projects/curl/windows/curl_config.h`**, not curl's `config-win32.h`, which is for
  Visual Studio 2010-2013 only since 8.13. It is made by curl's own CMake: configure `src` with
  `-A Win32` and `-A x64`, `-DCURL_TARGET_WINDOWS_VERSION=0x0600`, OpenSSL pointed at this LibreSSL (on MSVC
  `FindOpenSSL` reads `LIB_EAY_RELEASE`/`SSL_EAY_RELEASE`, not `OPENSSL_*_LIBRARY`), zlib, and zstd
  (`-DCURL_ZSTD=ON`, `ZSTD_INCLUDE_DIR`/`ZSTD_LIBRARY`), and the features
  `CURL_DISABLE_OPENSSL_AUTO_LOAD_CONFIG` on, everything else at curl's defaults (LDAP is Windows' own `wldap32`, which XP has); then take
  `lib/curl_config.h`. Only `SIZEOF_SIZE_T`, `SIZEOF_CURL_SOCKET_T` and `ssize_t` differ between the two,
  and the header picks them by `_WIN64`. Regenerate it after updating curl; the features belong there, not
  in `premake5.lua`.
- **Linux builds LibreSSL and curl too** (2026-11-05, `crypto_static`, `ssl_static`, `curl_static`; premake's `TLS`
  list), so a program there can link them statically and run without the libssl/libcurl packages (jbuild's
  `TLS_LDLIBS`/`CURL_LDLIBS`). LibreSSL's Linux defines are what its own CMake finds on glibc 2.39, less
  `arc4random_buf`, `strlcpy` and `strlcat` (glibc has them only from 2.36/2.38), which come from LibreSSL's compat
  sources instead. `Projects/curl/linux/curl_config.h` was made by curl 8.23.0's CMake on Ubuntu 24.04 x64 with TLS,
  zlib, zstd and the optional libraries off (`-DCURL_ENABLE_SSL=OFF -DCURL_USE_OPENSSL=OFF -DCURL_ZLIB=OFF
  -DCURL_ZSTD=OFF -DCURL_BROTLI=OFF -DUSE_NGHTTP2=OFF -DUSE_LIBIDN2=OFF -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF
  -DCURL_USE_GSSAPI=OFF -DCURL_DISABLE_LDAP=ON`), as the Apple one, the defines adding TLS and compression; its CA
  bundle and path, which CMake wrote as "none", are taken out (Galactic gives curl its certificates in memory). It
  says `SIZEOF_SIZE_T 8`: x64 only. Seen: Galactic's UnitTests and a server program
  linked with them on Linux, `ldd` showing no libcurl, libssl or libcrypto, the tests passing and the server running.
- **FreeBSD and macOS build LibreSSL and curl too** (2026-12-12, the user's call: one curl and TLS everywhere, so we
  control the version; jbuild links them statically there as on Linux, and on Apple adds the SystemConfiguration and
  CoreFoundation frameworks curl's `macos.c` needs). `Projects/curl/freebsd/curl_config.h` was made by curl 8.23.0's
  CMake cross-configured against a FreeBSD 14.3 sysroot (clang 19 `--target=x86_64-unknown-freebsd14.3`, lld) with
  Linux's options, `CURL_OS` set to "FreeBSD" (the cross-configure wrote the triple); LibreSSL's FreeBSD defines and
  compat sources (freezero, recallocarray, syslog_r - its libc has the rest) are what its own CMake found the same way.
  `Projects/curl/apple/curl_config.h` was made again with curl 8.23.0's CMake on macOS 26 (SDK 27, arm64, deployment
  13.0), Linux's options; it was 8.12.1's. All three have HSTS and HTTP signatures off - curl's CMake turns them off
  when TLS is off at configure time - and the threaded resolver.

## zstd (`Projects/zstd`)

- **1.6.0, stock** (2026-12-09, from 1.5.7, added 2026-11-02; tarball checked against the release's `.sha256`), for Galactic's own use and for curl, which accepts zstd responses (`HAVE_ZSTD`). `zstd_static` and `zstd.dll` from `lib/`
  (common, compress, decompress, dictBuilder), with `zstd.h`, `zdict.h` and `zstd_errors.h` in `include\`.
  Two symlinks in the release's command-line tests (`tests/cli-tests/bin/unzstd`, `zstdcat`) cannot be made
  on Windows and are left out; nothing builds from them.
- **Multithreaded compression is built in** (`ZSTD_MULTITHREAD`, as zstd's own CMake does), but no thread starts
  unless a caller sets `ZSTD_c_nbWorkers`. On Windows it uses Vista's condition variables; YY-Thunks supplies them
  on XP, and the XP check on `zstd.dll` is clean (it imports only `KERNEL32` and the CRT).
- **`ZSTD_DISABLE_ASM` everywhere**: the x86_64 assembly decoder is GCC/clang-only, and the Apple build compiles
  every architecture in one go. MSVC always uses the C decoder anyway.
- **No legacy formats** (frames from before zstd 0.8): `lib/legacy` isn't built and `ZSTD_LEGACY_SUPPORT` isn't
  defined, so it is 0 - 1.6.0's default in all its own build systems too, and the user's choice to keep (2026-12-09).
  A v0.7 frame is refused as `prefix_unknown`. 1.6.0 removed `ZSTD_copyCCtx`/`ZSTD_copyDCtx`, which nothing here
  used. Tested (x86/x64, Debug/Release, a program linking `zstd_static`): levels 1 to 22, 4 workers, a trained
  dictionary, a frame compressed by 1.5.7's DLL read back; `zstd.dll`'s imports are 1.5.7's exactly.

## LZMA SDK (`Projects/lzma`)

- **26.06** (2026-11-17, from 18.01, which nothing built: it was commented out of the CMake build and never in
  premake), Igor Pavlov's, public domain, `lzma2606.7z` from 7-zip.org's SDK page (the ip7z/7zip GitHub release).
  `src` keeps the release's `C` and `DOC` folders unchanged; its `Asm`, `CPP`, `CS`, `Java` and `bin` (prebuilt
  programs) are left out, as nothing builds from them.
- **`lzma_static` is the two decoders only**, `LzmaDec.c` and `Lzma2Dec.c`, plain C, built for every target. Not
  `Z7_LZMA_DEC_OPT` (its x86-64 assembly decoder). Nothing here packs, reads `.7z`/`.xz` or makes threads. Headers
  in `include\lzma\` (`#include <lzma/LzmaDec.h>`): `7zTypes.h`, `LzmaDec.h`, `Lzma2Dec.h` - a folder of their own,
  as the SDK's names (`7zTypes.h`, and `Compiler.h`/`Precomp.h` beside them) are too generic for `include\`. For
  disc images whose CHD hunks are LZMA (Galactic).
- Seen working (2026-11-17): x86 and x64, Debug and Release, and gcc 14 on Linux (Debian, WSL; no warnings at
  `-Wall -Wextra`), by a scratch test that packed noise, text and runs of 1 byte to 3 MB with the SDK's own encoder
  (compiled into the test only) and unpacked them through the library, LZMA and LZMA2: all 24 the same; and macOS
  (melanie, a universal arm64 + x86_64 build, run natively and under Rosetta), the same. The iOS, Android and
  FreeBSD fragments are generated with it, not built.

## zlib (`Projects/zlib`)

- **1.4, stock** (2026-11-13, from 1.3.1; tarball checked against zlib.net's SHA-256). `src` is the release's
  top-level files only - not `contrib`, `examples`, `test` or the per-platform folders - and `include` holds copies
  of its `zlib.h` and `zconf.h`, unchanged. After an update copy both again: consumers compile against `include`.
  `zlib_static` and `zlib.dll` (`ZLIB_DLL`) from `src/*.c`; `ZLIB_DEBUG=1` in Debug.
- **Our names are ours, not 1.4's CMake's**: its MSVC build now calls the libraries `libz`/`libzs`; premake keeps
  `zlib_static`/`zlib`, so nothing linking them changes.
- **64-bit offsets on Windows now need `_LARGEFILE64_SOURCE` or `_FILE_OFFSET_BITS=64`** in the program (1.4's
  note); `z_off_t` stays `long`, as in 1.3.1. Nothing here or in Galactic, ModLauncher or GTAC uses the `*64` gz
  functions (freetype's `src/gzip` is its own copy of zlib).
- Built x86 and x64, Debug and Release, with png, freetype, harfbuzz, libzip, curl and cairo rebuilt on it, no
  warnings; `zlib.dll` imports only `KERNEL32` and `msvcrt`, nothing XP lacks. A test linking `zlib_static` passed
  in all four: version, the crc32/adler32 check values, compress/uncompress at levels 1/5/9, gzip in memory, and a
  `.gz` file through `gzopen`.

## sqlite (`Projects/sqlite`)

- **3.55.0, stock** (2026-12-09, from 3.54.1; 3.51.0 before that): the six files of sqlite.org's `sqlite-autoconf-<n>.tar.gz` that are
  built or installed - `sqlite3.c`, `shell.c` (the CLI, not built), `sqlite3.rc` and `sqlite3rc.h` in `src`,
  `sqlite3.h` and `sqlite3ext.h` in `include` - checked against the download page's SHA3-256 (`hashlib.sha3_256`).
  The tarball's year folder isn't on the page's links: it is `https://sqlite.org/<year>/`. `sqlite3.rc` had been
  3.31.1's since 2020 (only its copyright URL differed); it is now the release's too.
- `sqlite3_static`, and `sqlite3.dll` with the version resource. No compile options of ours: sqlite's defaults
  (threadsafe 1). Galactic uses it (`Settings.cpp`, `InternetCache`).
- **XP**: compare the DLL's imports with the last build's after an update. 3.54.1's x86 DLL takes `GetDriveTypeW`,
  `GetFileSizeEx`, `GetOverlappedResult` and `SetFilePointerEx` where 3.51.0 took none (all Windows 2000), and no
  longer the ANSI and `LockFile` ones; `KERNEL32` and `msvcrt` only. 3.55.0's imports and exports are 3.54.1's
  exactly. Built x86 and x64, Debug and Release, no warnings; a test linking `sqlite3_static` passed in all four
  (version, JSON, a WAL database: 10,000 rows in a transaction, an indexed query, a rollback, read-only reopen,
  `integrity_check`; for 3.55.0 also a partial covering index and a JSON integer too big for 64 bits).

## SDL (`Projects/SDL`)

- **2.32.10** (2026-11-16, from 2.28.4), the newest SDL2: `src` is the `release-2.32.10` tag's source (GitHub's
  archive, as 2.28.4's was - it has `VisualC-GDK`, `visualtest` and the dotfiles the release tarball lacks), checked
  against the signed release tarball (Sam Lantinga's key, `1528635D8053A57F77D1E08630A59377A7763BE6`), less
  `.github`, `mingw`, `android-project-ant`, `VisualC/pkg-support` and `Xcode/SDL/pkg-support/resources/CMake`, as
  2.28.4's was. `VERSION` holds the version (no newline). `WhatsNew.txt` lists only new API and stops at 2.30.0: the
  release notes on GitHub are the only list after that.
- **Two changes of ours, put back after every update** (`git show 6554f5640`): `#define HAVE_LIBC 1` after the
  `HAVE_IMMINTRIN_H` block in `include/SDL_config_windows.h` (premake defines it too), and `SDL_DYNAMIC_API 0` in
  `src/dynapi/SDL_dynapi.h` (with it on, the `SDL_DYNAMIC_API` environment variable can load another SDL in its
  place). `SDL_revision.h` is the tag's, so `SDL_GetRevision()` is "".
- **Built on Windows** (`SDL2_static`, and `SDL2.dll` with the version resource) and macOS (its own file list); other
  targets take the system's SDL2, or only its headers. Every file 2.30 and 2.32 added is in a folder premake already
  globs, and their CMake's Windows sources are 2.28.4's, so neither list changed.
- **XP**: compare the DLL's imports with the last build's after an update. 2.32.10's take `EnumResourceNamesW`,
  `GetFileTime`, `GetMessageTime`, `MsgWaitForMultipleObjects` and, in Release, `TlsFree`, where 2.28.4's took none
  (all Windows 2000), and no longer `ExtractIconExW`; SDL loads anything newer itself. Exports: 2.28.4's 842 and
  `SDL_GameControllerGetSteamHandle`. Built x86 and x64, Debug and Release, no warnings; a test linking
  `SDL2_static` (x86, both configurations, under cdb) made a window and a Direct3D renderer, ran events and frames
  for two seconds and shut down. Not yet built on the Mac, and nothing run on XP.
- **macOS (2026-12-12): built, with EGL on.** 2.32 asks `#ifdef SDL_VIDEO_OPENGL_EGL` (2.28 asked `#if`), so our
  `SDL_VIDEO_OPENGL_EGL=0` no longer switched it off and the Cocoa sources wanted `<EGL/egl.h>`. It is built as SDL's
  own CMake builds it: `src/video/khronos` on the include path, `SDL_egl.c` and `SDL_cocoaopengles.m` compiled (libEGL
  is loaded only if a program asks for OpenGL ES). The GLES2 renderer still asks `#if`, so its `=0` stands.
- **On the Mac the headers project copies only the core set**: ogg, vorbis, theora, freetype (and the rest marked
  `systems = WINDOWS`) are not in `include/` there, so Galactic's Mac modules that need them (Audio, LucasFont, ...)
  don't compile against this tree - melanie's older `~/Scratch2/deps-make` copy has them. Not fixed yet; the GTAC server
  build only builds the Galactic libraries it links.

## libpng (`Projects/png`)

- **1.6.59, stock** (2026-11-13, from 1.6.50, for the CVE fixes in 1.6.52-1.6.59). `src` is the release tarball
  (sourceforge's, SHA-256 from libpng.org) less `.github`; `include` holds `png.h` and `pngconf.h` from it and
  **`pnglibconf.h` copied from `src/scripts/pnglibconf.h.prebuilt`** - the default configuration, what libpng's own
  CMake and configure produce. `src` has no `pnglibconf.h`, and premake puts `include` first, so that copy is what
  the library is compiled with: copy all three on every update. Until 1.6.59 it had been 1.6.18's (2015), so eXIf,
  cICP, cLLI, mDCV and the simplified stdio writer were never built; they are now (and exported from the DLL).
- **Built from a named list** (`PNG_SOURCES` in premake5.lua), plus `intel/` SSE2 filters on Windows; check those
  files still exist after an update. `libpng16.dll` links `zlib.dll`.
- **Tested with libpng's own `pngtest.c`** (in `src`), compiled against `png_static` and `zlib_static`: it passes
  on `pngtest.png` and every image of `contrib/pngsuite` (`pngtest -m <files>`), and refuses all 23 of
  `contrib/testpngs/crashers` with an error, no crash - x86 and x64, Debug and Release. freetype and cairo were
  rebuilt on it. The DLL imports `KERNEL32`, `msvcrt` (1.6.59 adds `ferror` and `remove`) and `zlib.dll` only.

## FreeType (`Projects/freetype`)

- **2.15.0** (2026-11-13, from 2.14.1): the release tarball's `builds`, `include` and `src`, stock but for **two lines
  of `include/freetype/config/ftoption.h`**, put back after every update: `FT_CONFIG_OPTION_SYSTEM_ZLIB` (our zlib, not
  the copy in `src/gzip`) and `FT_CONFIG_OPTION_USE_PNG` (colour bitmap glyphs - CBDT/sbix emoji - through our
  libpng). `FT_CONFIG_OPTION_USE_BZIP2` is off, so `bzip2/ftbzip2.c` compiles to nothing. Savannah gives no hashes:
  the `.sig` checks against Werner Lemberg's key `E30674707856409FF1948010BE6C3AAC63AD8E3F` (keyserver.ubuntu.com),
  the key 2.14.1 was signed with too.
- **Built from a named list** in premake5.lua, one file per module. **A new module must be added there**: 2.15.0 added
  `hvf` (Apple's HVF fonts) and lists it in `include/freetype/config/ftmodule.h`, so without `hvf/hvf.c` the link
  fails on `hvf_driver_class`. Compare `ftmodule.h` and CMakeLists.txt's `BASE_SRCS` with the last release's on an
  update. `FT_CONFIG_OPTION_HVF` (linking Apple's library) stays off; the module is then an empty driver, as in
  freetype's CMake build without it.
- Built x86 and x64, Debug and Release, with harfbuzz, cairo and RmlUi rebuilt on it, no warnings; the DLL imports
  the same 97 as 2.14.1's (`KERNEL32`, `msvcrt`, `libpng16`, `zlib`). A test linking `freetype_static` passed in all
  four: Arial rendered, Segoe UI Emoji (COLR) and a Noto Color Emoji subset (CBDT, PNG through libpng) rendered in
  BGRA, Bahnschrift's variation axes set, both faces of `cambria.ttc` opened. A Debug build prints
  `FT_Stream_Open: could not open` for each resource-fork name it tries when a font fails to open
  (`FT_DEBUG_LEVEL_ERROR`) - noise, not the error.

## GLEW (`Projects/glew`)

- **2.3.1, stock** (2026-11-13, from 2.1.0 of 2017; tarball checked against the SHA-256 GitHub gives for the release
  asset), Windows only, for Galactic's OpenGL device (`GL/glew.h` with `GLEW_STATIC`; GTAC and GalacticSamples link
  `glew_static`). Not the whole release: its `build`, `doc`, `include` and `src`, and `LICENSE.txt`, at the top of
  `Projects/glew` as before (2.1.0's copy was those four, unchanged). `glew_static` is `src/glew.c` alone.
- **XP**: the library needs only `glGetString`, `glGetIntegerv`, `wglGetProcAddress` and `wglGetCurrentDC` from
  `opengl32` (the Debug lib's undefined symbols - the Release lib is `/GL`, so it has none to list); everything else
  goes through `wglGetProcAddress`. Tested, x86 and x64, Debug and Release: a WGL context, `glewInit`, `wglewInit`, then
  a shader, a VBO and a framebuffer object drawn through what GLEW found and read back. **A `GLEW_VERSION_x_y` can be
  false where the driver reports that version**: GLEW clears it when any of the version's functions is missing - this
  laptop's Intel driver says 4.6 in a compatibility context and gets 3.0 but not 4.5 or 4.6, the same with 2.1.0.

## PCRE2 (`Projects/pcre2`)

- **10.49, stock** (2026-11-13, from 10.31 of 2018; tarball checked against the SHA-256 GitHub gives for the release
  asset, and its signature from Nicholas Wilson's key `BACF71F1...FB63B406`), Windows only. `src` is the whole release.
  Nothing in Galactic, ModLauncher, GTAC, GTAC-Server, GalacticSamples or GalacticTools links it.
- **`pcre2-8_static` and `pcre2-8.dll`: the 8-bit library with Unicode and no JIT.** 10.31 was built without Unicode;
  it was turned on with 10.49 (the user's call, 2026-11-13) - the release's default, and what makes `PCRE2_UTF`,
  `PCRE2_UCP`, `(*UTF)`, `\p{..}`, `\P{..}` and `\X` work. The API is the same either way, and a pattern using none of
  those matches as before (the release's non-UTF tests pass with the same expected output). The cost is the Unicode
  tables: the x64 Release DLL was 267 KB without and 479 KB with, built plainly with `cl /O2` (385 KB as built here).
  A caller taking patterns from elsewhere can keep them out of UTF mode with `PCRE2_NEVER_UTF`.
- The sources are `CMakeLists.txt`'s `PCRE2_SOURCES`, read from it by premake. Beside `src`, ours: `config.h`, made by
  the release's CMake (`-DPCRE2_SUPPORT_UNICODE=ON -DPCRE2_SUPPORT_JIT=OFF -DPCRE2_BUILD_TESTS=OFF
  -DPCRE2_BUILD_PCRE2GREP=OFF -DPCRE2_SUPPORT_LIBZ=OFF -DPCRE2_SUPPORT_LIBBZ2=OFF -DPCRE2_SUPPORT_LIBREADLINE=OFF
  -DPCRE2_SUPPORT_LIBEDIT=OFF`, the same file for Win32 and x64); `include/pcre2.h`, a copy of
  `src/src/pcre2.h.generic`; `pcre2_chartables.c`, a copy of `src/src/pcre2_chartables.c.dist` (what CMake copies).
  Take all three again on an update.
- The DLL exports `libpcre2-8.sym.in`'s 79 functions, and imports `KERNEL32` and `msvcrt` alone. Tested, x86 and x64,
  Debug and Release, statically and through the DLL (UTF-8 subjects, properties, caseless outside ASCII, `\X`, an
  invalid UTF-8 subject refused); and the release's own `pcre2test.c` (with `pcre2posix.c`) linked against
  `pcre2-8_static` passes `RunTest.bat` in all four - 23 tests, only the JIT, 16/32-bit and EBCDIC ones skipped.
  **`pcre2test` needs a big stack**: the release's CMake links it with `/STACK:2500000`, which is enough in Release;
  Debug needs more (8 MB passed) - test 8 raises `parens_nest_limit` to 1000 and 2000 and nests 793 groups, and
  compiling that overflows 2.5 MB in Debug (`c00000fd` under cdb). Without even that, test 2's "large nest" overflows
  in x64 Debug. The library's own default limit (250) is what keeps compiling within an ordinary stack.

## MinHook (`Projects/MinHook`)

- **Master at `8af6b4acae5a9388fd742b56fa79ece89d96f823` (2026-09-07), stock** (2026-11-13, the user's choice over the
  v1.3.4 release of 2025-03), Windows only; `VERSION` says `1.3.4+` and the commit. It replaced a 2021 master snapshot
  from between 1.3.3 and 1.3.4 (added 2021-08-25; it had no `VERSION`). Not the whole tree: its `dll_resources`,
  `include` and `src`, and `LICENSE.txt`, at the top of `Projects/MinHook` as before. For ModLauncher's `HackSupport`
  (GTAC links it too).
- **Why master**: 17 commits past 1.3.4, from the maintainer - trampoline jump operands signed (a negative offset was
  stored unsigned), a missing `VirtualQuery` check, and a rework of the instruction-length decoder (HDE, `src/hde`,
  both 32- and 64-bit; VEX/EVEX/XOP, the `0F 38`/`0F 3A` maps, bounds-checked reads, table fixes, checked by them
  against Zydis and Intel XED). A function the old decoder couldn't measure was refused (`MH_ERROR_UNSUPPORTED_FUNCTION`);
  more functions can be hooked now - one starting with AVX instructions, for one.
- **Checked against dumpbin**: every instruction `dumpbin /disasm` finds in `ntdll`, `kernelbase`, `ucrtbase`, `d3d11`
  and `d3dcompiler_47` (System32 and SysWOW64, 6.7 million) measured by HDE: the new one gives dumpbin's length for
  every one; the old one differed on about 5,600, nearly all flagged as errors (so refused), but some **wrong and not
  flagged** - `popcnt` (`F3 0F B8`) and `psadbw` (`66 0F F6`) - which could have made a bad trampoline. What the new one
  still flags (and MinHook refuses) is undecodable as code anyway - `lock ret`, `lock push`, data in the code section.
  The scratch harness wasn't kept: dumpbin's output parsed to each instruction's bytes, then `hde32_disasm`/
  `hde64_disasm` over them (dumpbin indents a continuation line 12 spaces after an 8-digit address, 20 after 16).
- Tested, x86 and x64, Debug and Release, static and DLL: a C function hooked and unhooked 2000 times while another
  thread calls it, `MH_CreateHookApi` (`GetCurrentProcessId`, `QueryPerformanceFrequency`) through the queue, and
  hand-written functions starting with AVX (`vmovdqu`, `vzeroupper`), a `jmp rel32`, a `jmp rel8` and a `je` backwards,
  each through its detour and its trampoline. The old copy refused only the AVX one. Hooking on and off is slow either
  way (about 70 ms here: every switch snapshots every thread on the system with ToolHelp) - no change. The DLL imports
  `KERNEL32` and `msvcrt`, and exports the `.def`'s 12 functions.

## pixman and cairo (`Projects/pixman`, `Projects/cairo`)

- **pixman 0.46.4 and cairo 1.18.6** (2026-11-13, from 0.38.4 and 1.16.0, both of 2018-2019; tarballs checked against
  the `.sha512`/`.sha256sum` cairographics.org gives beside them), Windows only, updated together - cairo is pixman's
  only user here. `src` is each whole release (pixman's but for twelve `.gitlab-ci.d/meson-cross` symlinks `tar` can't
  make on Windows). pixman is stock; **cairo is stock but for upstream commit `a1718af9`** ("Win32: Fix build with
  DWrite disabled", 2026-09-22, after 1.18.6): without it `src/win32/cairo-win32-system.c` doesn't compile with
  DirectWrite off - `CO_MTA_USAGE_COOKIE` undeclared (`WIN32_LEAN_AND_MEAN` keeps the COM headers out), and a call to
  `cairo_win32_dwrite_finalize` - in upstream's own meson build as much as ours. Drop it at the next release.
- **Both build with meson now** (cairo 1.18 dropped autotools and its Win32 makefiles), so premake reads the source lists
  from their `meson.build`s (`meson_files`/`meson_dict_files`): pixman's `pixman_files`; cairo's `cairo_sources` plus
  `cairo_feature_sources` for the features we have. The generated headers were made by each release's own meson,
  x86 and x64 (meson, ninja and pkgconf from PyPI in a venv, run inside `vcvarsall`; for cairo, `.pc` files pointing
  at Dependencies' own `include` and `Lib/<arch>/v143_static/Release` static libraries, `--wrap-mode=nofallback
  -Db_vscrt=mt`). pixman: `-Ddefault_library=static -Dtls=disabled`, every SIMD option off, no tests, demos, OpenMP,
  GTK or libpng; it gives `pixman-config.h` (beside `src`, the same for both) and `pixman-version.h`
  (`include`, with a copy of `src/pixman/pixman.h`). cairo: freetype, png and zlib enabled; dwrite, fontconfig,
  quartz, tee, xcb, xlib, glib, spectre, symbol-lookup, lzo, tests off; it gives `config.h` (beside `src`; x86 and x64
  differ only in `SIZEOF_SIZE_T`/`SIZEOF_VOID_P`, merged with `#ifdef _WIN64`) and `cairo-features.h` (`include`,
  with copies of `src/src`'s public headers). Make all of them again on an update. The defines and flags in premake
  are meson's compile line.
- **What changed in what consumers get**: pixman's `include` used to hold copies of its private headers too
  (`pixman-private.h` and five more) - now only `pixman.h` and `pixman-version.h`. cairo has the same surfaces and font
  backends as 1.16 (win32 surface and fonts, FreeType, PNG, PS, PDF, SVG, script); the old hand-made
  `cairo-features.h` also said `CAIRO_HAS_GOBJECT_FUNCTIONS`, which nothing built, and `cairo-gobject.h` is gone.
  FreeType 2.13+'s colour glyphs are new (`HAVE_FT_COLR_V1`, `HAVE_FT_SVG_DOCUMENT`). Every function 1.16's headers
  declared is still exported, and 15 are new (colour fonts, hairlines, dithering, PDF metadata). **A program linking
  `cairo_static` now needs `ole32.lib`** (`CoInitializeEx`), besides gdi32, msimg32 and user32.
- **pixman is plain C, as before**, and **`PIXMAN_NO_TLS`, as before**: meson's TLS is `__declspec(thread)`, which a
  `LoadLibrary`'d module can't have on XP, and pixman's `TlsAlloc` path is MinGW-only - so its fast-path cache is one
  static for every thread. Six threads drawing the same scene at once all matched one thread's, pixel for pixel.
- **XP**: cairo 1.18 is written for Vista - meson compiles it with `_WIN32_WINNT` Vista (kept), and it uses SRW locks
  and `InitOnce`, which YY-Thunks gives every DLL and program the XP target builds (`cairo.dll` imports nothing newer
  than XP). **It also sets itself up from a TLS callback** (`.CRT$XLD`, forcing `_tls_used`), not `DllMain` - mutexes,
  per-thread data, freeing a thread's data when it ends - and keeps per-thread data in `_Thread_local` (hence
  `/std:c11`). That works on XP in a DLL `LoadLibrary`'d after start too (an injected hack), where XP's own loader
  would skip it: jbuild's `yy-thunks-tls` (on by default) gives every DLL YY-Thunks' entry point, which sets up the
  module's TLS and runs its callbacks itself (the user, 2026-11-13). Nothing calls cairo yet (GTAC's and
  GalacticSamples' link lines name `cairo_static`/`pixman_static`, but no code includes `cairo.h` - GUITest's
  `USE_CAIRO` is defined and unused), so the linker leaves it out until something does.
- Tested, x86 and x64, Debug and Release, static and through `cairo.dll`, ten runs each: shapes, gradients, clipping and
  dashes on an image surface (exact pixels), a PNG out and back identical, text through the win32 font backend (the toy
  API and a `LOGFONTW`) and through FreeType (Arial, and Segoe UI Emoji's COLR glyphs in colour), PDF, SVG and
  PostScript surfaces into memory, a win32 DIB surface, and the threads above. **A test mistake worth knowing**: an
  `FT_Face` handed to `cairo_ft_font_face_create_for_ft_face` must be freed from the font face's destroy callback
  (`cairo_font_face_set_user_data`), not after `cairo_font_face_destroy` - cairo's caches keep the face, keyed by the
  `FT_Face` pointer, and a new face at a freed one's address got its stale entry, no size set, and FreeType 2.15's
  `ft_glyphslot_preset_bitmap` (width over 16 x ppem) refused it as `Raster_Overflow`, on a third of runs.

## libogg (`Projects/ogg`)

- **1.3.6, stock** (2026-11-13, from 1.3.4; tarball checked against xiph's `SHA256SUMS`). `src` is the whole release;
  `include/ogg` - searched before `src/include` - holds copies of its `ogg.h` and `os_types.h`, copied again on an
  update, and **`config_types.h`, written by hand** (`<stdint.h>` types; the release has only `config_types.h.in`,
  which configure fills in). `os_types.h` uses it only on the generic Unix path; Windows and Apple have sections of
  their own. Keep it unless `config_types.h.in` changes (it didn't from 1.3.4 to 1.3.6).
- `ogg_static`, and `libogg.dll` with `ogg.lib` as its import library, exporting through **`Projects/ogg/ogg.def`,
  not the release's `src/win32/ogg.def`** (2026-11-13). The release's says `LIBRARY ogg`, so `ogg.lib` named
  `ogg.dll` (and the link warned `LNK4070`): every DLL linked against it - `FLAC.dll`, `vorbis.dll`, `vorbisfile.dll`,
  `theora.dll`, Debug and x64 too - imported a file that doesn't exist and could not load. Nothing had loaded them
  (their users link the static libraries). Ours is an older copy of upstream's with a bare `LIBRARY` - the linker
  then names the DLL it builds - and the same 66 exports: **compare its exports with the release's on an update**.
  Seen: all 16 of those DLLs import `libogg[_d][_x64].dll` and `LoadLibrary` succeeds on each. (A `LoadLibrary`
  test from the Microsoft Store `pwsh` fails with 126 regardless: a packaged app doesn't search the current folder
  or `PATH` for a DLL's own dependencies. Use Windows PowerShell.)
- Built x86 and x64, Debug and Release, with vorbis, vorbisfile, theora and FLAC rebuilt on it; the DLL's imports
  and 66 exports are 1.3.4's. A test linking `ogg_static`, `vorbis_static` and `vorbisfile_static` passed in all four:
  1-32-bit fields through `oggpack`, 300 packets of 0 to 200,000 bytes through 211 pages and back through
  `ogg_sync` in uneven chunks, a damaged page caught by its CRC, and a 5.5-minute Ogg Vorbis file decoded to exactly
  `ov_pcm_total` samples and seeked.

## Theora (`Projects/theora`)

- **1.2.0, stock** (2026-11-13, from 1.1.1 of 2009; tarball checked against xiph's `SHA256SUMS`), Windows only. `src`
  is the whole release. Nothing here or in Galactic, ModLauncher, GTAC, GalacticSamples or GalacticTools links it.
- **The sources are the release's `win32/VS2010/libtheora` project's** - decoder and encoder in one library, without
  `lib/encoder_disabled.c` (stubs for a build with no encoder, excluded there too). 1.2.0 moved `lib/cpu.c` to
  `lib/x86_vc/x86cpu.c` (and `x86/x86cpu.c` for GCC).
- **Plain C everywhere: no `OC_X86_ASM`**, though that project sets it on Win32. Its `x86_vc` MMX code (MSVC inline
  asm) decodes wrongly with v143: Firefox's `A4.ogv` and `bug520908.ogv` (`dom/media/test`) hashed differently from
  the C build in every frame, and FFmpeg's decoder (`-f rawvideo -pix_fmt yuv420p`, FNV-1a over the frames) agrees
  with the C build bit for bit. The encoder's output was the same either way. Before 1.2.0 it was never defined
  here either.
- `libtheora.def` (ours, beside `src`) exports the 56 functions of the release's `win32/xmingw32/libtheoradec-all.def`
  and `libtheoraenc-all.def` together - compare on an update. Tested, x86 and x64, Debug and Release, linking
  `theora_static` and `ogg_static`: 48 frames encoded and decoded back (luma PSNR 46.8 dB), and both videos decoded
  to FFmpeg's exact frames.

## FLAC (`Projects/flac`)

- **1.5.0, stock** (2026-11-13, from 1.3.2 of 2016; tarball checked against xiph's `SHA256SUMS`), built for every
  target since 2026-11-17 (FLAC and FLAC++, headers in `include\FLAC`, `include\FLAC++` everywhere). `src` is the
  release; the 1.3.2 copy also held 66 `PaxHeaders.29360` folders, tar metadata unpacked as files, gone now.
  Its users are the CHD disc image readers (GalacticSamples' `HarryPotter/Shared/DiscImage.cpp`, GalacticTools' `g7z`
  and `gmount`): the stream decoder only (`FLAC__stream_decoder_init_stream` and `process_single`), linking
  `FLAC_static` and `ogg_static`. Galactic's own FLAC playback is dr_flac, in miniaudio.
- **`Projects/flac/config/config.h` is ours**, in place of the one FLAC's CMake writes from `config.cmake.h.in`
  (`HAVE_CONFIG_H`, FLAC and FLAC++ both, as CMake has it). It works out from the compiler's own macros what CMake
  would find, so **one compile serves every target** - a universal Apple build does arm64 and x86_64 at once, so
  nothing can come from premake's architecture. On x86/x64: intrinsics (`FLAC__HAS_X86INTRIN 1`), SSE always and
  AVX2/FMA chosen at run time (`FLAC__USE_AVX`; `cpu.c` checks OSXSAVE before `xgetbv`, so XP takes the SSE or C
  paths), `HAVE_CPUID_H` off MSVC. On arm64: the encoder's NEON (`FLAC__CPU_ARM64`, `FLAC__HAS_NEONINTRIN`,
  `FLAC__HAS_A64NEONINTRIN` - only CMake ever set these; `cpu.h` finds x86 itself but not arm64).
  `ENABLE_64_BIT_WORDS` where pointers are 64-bit (CMake leaves it 0; Windows x64 has always had it). Off Windows:
  `HAVE_FSEEKO`, `HAVE_SYS_PARAM_H`, the `__builtin_bswap` pair, `_GNU_SOURCE`. Several of its macros are
  `#cmakedefine01`, tested by value: define them 0 or 1, not just defined. Keep it in step with `config.cmake.h.in`
  on an update.
- **AVX2 and FMA are four encoder files** (`fixed_intrin_avx2.c`, `lpc_intrin_avx2.c`, `lpc_intrin_fma.c`,
  `stream_encoder_intrin_avx2.c`); the decoder uses none of it, nor SSE or NEON - it is plain C. clang and gcc compile
  just those functions for AVX2 by FLAC's own `__attribute__((target))` (`FLAC__SSE_TARGET`), so they need no flag;
  MSVC has no such attribute, so those four files alone get `/arch:AVX2` (x86/x64 only), as CMake does. `/fp:fast`
  with MSVC; elsewhere CMake's four `-fassociative-math -fno-signed-zeros -fno-trapping-math -freciprocal-math`
  (not `-ffast-math`). `win_utf8_io.c` is Windows' only. **1.4 removed the ia32 NASM assembly**, so the NASM build
  step (and Dependencies' `nasm_path()`) is gone. No multithreaded encoding (needs pthreads). `deduplication/*.c`
  are `#include`d by `bitreader.c` and `lpc.c`: the glob stays one level. The version is read from the release's
  CMakeLists.txt (`project(FLAC VERSION ...)`).
- **API**: 1.5.0 is API version 14 (`FLAC_API_VERSION_CURRENT`), and only adds (chained Ogg streams, encoder threads,
  a minimum bitrate): the DLL exports all 290 of 1.3.2's, 306 now. FLAC++ warns C4005 (`M_LN2`, defined by
  `share/compat.h` and again by `corecrt_math_defines.h` under the workspace's `_USE_MATH_DEFINES`): the same value.
- Tested, x86 and x64, Debug and Release, linking `FLAC_static` and `ogg_static`: a stereo signal encoded and
  decoded back bit for bit through `init_stream`, native and Ogg FLAC (an Ogg encoder that can seek needs a read
  callback too - without one `finish` crashes); Firefox's test files (24-bit, 16-bit mono and stereo) decoded to
  their STREAMINFO length with MD5 checking; a truncated crash-test file and an invalid one refused, no crash.
  Again for every target (2026-11-17), mono and stereo, 16 and 24 bits, at levels 0 and 8 (8 takes the AVX2/FMA or
  NEON code where there is any), native and Ogg, all bit for bit, and the same files with the same results: Windows
  x86 and x64, Debug and Release; Linux x64 (gcc 14, Debian in WSL, no warnings; a CPU with AVX2); macOS universal
  (melanie), arm64 natively and x86_64 under Rosetta, Debug and Release - its arm64 slice has the NEON functions and
  no x86 ones, its x86_64 slice the reverse. iOS, Android and FreeBSD: fragments generated, not built.

## jpeg (`Projects/jpeg`)

- **libjpeg-turbo 3.2.1, stock** (2026-11-05, replacing IJG libjpeg 6b from 1998), still `jpeg_static`. `src` is the
  release tarball unchanged; built for every target now (6b was Windows-only), with `jpeglib.h`, `jmorecfg.h`,
  `jerror.h` and `jconfig.h` in `include\`. Galactic reads JPEG images with it (`CMipLevel::LoadJPEG`).
- **Plain C: no SIMD, so no NASM** (`WITH_SIMD` undefined), as the user asked: the x86 SIMD code needs NASM to build,
  and plain C runs on any CPU XP does; it also lets one Apple compile serve every architecture. Arithmetic coding is in; the TurboJPEG API and the tools are not built.
- **The source list is the release's own `CMakeLists.txt` `JPEG_SOURCES`** plus `jaricom`/`jcarith`/`jdarith`; after an
  update, take it again from there. Since 3.0 a third of the files are compiled once per sample size (8, 12 and 16
  bits): the release's `src/src/wrapper/<name>-<bits>.c` each define `BITS_IN_JSAMPLE` and include the file, so
  premake lists the wrappers (`JPEG_WRAPPED` in premake5.lua) rather than compiling one file three times.
- **`jconfig.h` (`include/`, public) and `jconfigint.h`/`jversion.h` (`config/`, the library's own) are written by
  hand** from the release's `.in` templates, for every target at once: the 6.2 API (`JPEG_LIB_VERSION 62`),
  `SIZEOF_SIZE_T` and the inline/visibility/thread-local spellings chosen by the preprocessor. Regenerate them from
  the new templates after an update. On Windows `jconfig.h` keeps libjpeg's `boolean` = `unsigned char` (as 6b's did),
  guarded against `rpcndr.h`. Only TurboJPEG uses thread-local storage, and YY-Thunks makes it work on XP anyway.
- **After updating to it, build the `headers` project** before anything that uses it: `include\` still holds 6b's
  `jpeglib.h`/`jmorecfg.h`, and Galactic then fails to compile (`JCS_EXT_BGRA` undeclared, `INT32` redefined).
- Built and tested on Linux and Windows (2026-11-05: x86 and x64, Debug and Release; through Galactic, every one of
  10,970 JPEGs on the laptop decoded with no crash under cdb, and a sample matched Windows' own decoder pixel for
  pixel); the macOS, iOS and Android builds of it are untested. `Projects/jpeg/CMakeLists.txt` has the same list for
  the old CMake build.

## HarfBuzz (`Projects/harfbuzz`)

- **15.2.0, stock** (2026-12-09, from 15.1.0; 2.6.6 of 2020 before that; tarball checked against the SHA-256
  GitHub gives for the release asset), Windows only. `Projects/harfbuzz/src` is the release's `src` folder alone (8.7 MB of the 111 MB
  tarball); its `*.h` - all public, `hb*.h` - are copied to `include\`. Linked by GTAC's client programs
  (`harfbuzz_static`) but called by nothing yet - freetype's `FT_CONFIG_OPTION_USE_HARFBUZZ` is off; it is there for
  LucasGUI's planned shaping.
- **`harfbuzz` is the amalgamated `harfbuzz.cc`** with FreeType (`HAVE_FREETYPE=1`); the other backends in it (GDI,
  DirectWrite, Uniscribe, CoreText, glib, Graphite2, wasm) compile to nothing without their `HAVE_*`. `/bigobj` and
  `/utf-8`, as harfbuzz's own builds give MSVC (x64 Debug fails C1128 without `/bigobj`).
- **`harfbuzz-subset` is meson's `hb_subset_sources`**, read from `src/meson.build` by premake - not
  `harfbuzz-subset.cc`, which despite its name holds most of libharfbuzz too. meson's list repeats five of
  libharfbuzz's files (`hb-static`, `hb-number`, `hb-ot-cff1/2-table`, `OT/Var/VARC/VARC`); since our libharfbuzz is
  one amalgamated object, a static subset with them failed to link beside `harfbuzz_static` (LNK2005). So the static
  library leaves out whatever `harfbuzz.cc` includes (premake works it out; 18 of 23 files) and a program links both;
  the DLL keeps all 23, as `harfbuzz.dll` exports none of those internals.
- **API**: `harfbuzz.dll` exports all 384 of 2.6.6's functions (564 in 15.1.0, 566 in 15.2.0, which added
  `hb_font_create_without_funcs_or_fail` and `hb_ot_layout_get_extender_glyphs`; its imports are 15.1.0's). `harfbuzz-subset` lost 2.6.6's subset API
  (`hb_subset`, `hb_subset_input_set_drop_hints`/`retain_gids`/..., 12 in all) for `hb_subset_or_fail` and
  `hb_subset_input_set_flags`. New imports are CRT functions XP's msvcrt has, and `InitializeCriticalSection`.
- Tested, x86 and x64, Debug and Release, linking `harfbuzz_static` and `harfbuzz-subset_static` together with
  freetype: Latin kerning through `hb-ft` (Arial has no `fi` ligature), Arabic lam-alef ligature and right-to-left
  clusters, Devanagari reordering (Nirmala UI: the i sign before its consonant), and Arial subset to "Hello" (5 of
  4652 glyphs), which FreeType opens with the right cmap. 15.2.0 passed the same.

## libzip (`Projects/libzip`)

- **1.12.1, stock** (2026-11-13, from 1.5.1 of 2018; tarball checked against the SHA-256 GitHub gives for the
  release asset), Windows only, `zip_static`. `src` is the release less `examples`, `man`, `regress` and `src` (the
  tools). Nothing here or in Galactic, ModLauncher, GTAC, GalacticSamples or GalacticTools links it (Galactic reads
  zips itself).
- **Three files beside `src` are made by libzip's own CMake** (`cmake -S <release> -B <dir> -G "Visual Studio 17
  2022" -A Win32` and `-A x64`, `-DBUILD_SHARED_LIBS=OFF -DBUILD_TOOLS=OFF -DBUILD_REGRESS=OFF -DBUILD_OSSFUZZ=OFF
  -DBUILD_EXAMPLES=OFF -DBUILD_DOC=OFF -DENABLE_BZIP2=OFF -DENABLE_LZMA=OFF -DENABLE_ZSTD=OFF
  -DENABLE_COMMONCRYPTO=OFF -DENABLE_GNUTLS=OFF -DENABLE_OPENSSL=OFF -DENABLE_WINDOWS_CRYPTO=OFF
  -DZLIB_INCLUDE_DIR=<Dependencies>/include -DZLIB_LIBRARY=<...>/zlib_static.lib`), and made again after an update:
  `config.h` (the two arches' merged - they differ only in `SIZEOF_SIZE_T`, chosen by `_WIN64`, and
  `HAVE_GETSECURITYINFO`, which `check_function_exists` misses on Win32 because the export is decorated
  `_GetSecurityInfo@32`, so it is on for both); `zipconf.h` (the same for both); and `zip_err_str.c`, the error
  strings its CMake generates from `zip.h` and `zipint.h` at build time (`cmake --build <dir> --target zip`, then
  take `<dir>/lib/zip_err_str.c`). The 1.5.1 `config.h` was hand-written for 32-bit only: `SIZE_T_LIBZIP 4`, so x64
  builds had `ssize_t` as `int`.
- **Sources**: `lib/CMakeLists.txt`'s `ZIP_SOURCES`, read by premake, plus its `if(WIN32)` branch's (named in
  premake5.lua) and `zip_err_str.c`: 121 files, the same list CMake's own project compiles. Deflate only (zlib); no
  bzip2/lzma/zstd, and no crypto backend, so no WinZip AES (the Windows one is BCrypt, Vista's) - traditional PKWARE
  encryption is still there. `WIN32_LEAN_AND_MEAN`, as its CMake defines. `zip.h` (from `src/lib`) and `zipconf.h`
  are what `include\` gets.
- **XP**: its Windows imports are all there (`CreateFileW`, `GetFileSizeEx`, `SetFilePointerEx`, `MoveFileExW`,
  `GetSecurityInfo`, `CryptAcquireContextW`/`CryptGenRandom`); a consumer links `advapi32`. Tested, x86 and x64,
  Debug and Release: an archive written with stored and deflated entries, a UTF-8 name and comments, read back with
  `ZIP_CHECKCONS` and CRCs; a file replaced and one deleted, then read again; an archive in memory; the error
  strings.

## AngelScript (`Projects/angelscript`)

- **2.39.0, stock** (2026-11-13, from 2.38.0 of 2026-11-02), for Galactic's AngelScript backend. `src` is the SDK
  folder of the release zip unchanged (angelcode.com gives no checksum, and the GitHub mirror stopped at 2.38.0). `angelscript_static` and `angelscript.dll` (`ANGELSCRIPT_EXPORT`; a consumer of the DLL defines
  `ANGELSCRIPT_DLL_LIBRARY_IMPORT`) from `angelscript/source`; `angelscript_addons_static` from the add-ons a host
  registers (string, array, dictionary, any, handle, weakref, math, grid, datetime, serializer, helper, context
  manager, builder). Left out: `scriptfile` (scripts touching files directly), `scriptsocket` (Windows sockets)
  and `debugger` (a console debugger). The add-ons export nothing, so they are static only and work with either.
- **Headers**: `angelscript.h` in `include\` (every add-on includes it as `<angelscript.h>`), the add-ons' headers
  and `aswrappedcall.h` flattened into `include\angelscript\` (`#include <angelscript/scriptarray.h>`). Of the
  add-ons only `scriptfile` includes another by relative path, and it is not copied.
- **`AS_MAX_PORTABILITY` everywhere, and a consumer must define it too.** Natives are then registered through the
  generic calling convention only (`asCALL_GENERIC`; anything else is refused at run time), which needs none of
  the per-platform assembly (`as_callfunc_*.asm`/`.S`), so the same sources build for every target. The add-ons
  carry their own generic wrappers for it.
- XP: the Vista-only `InitializeCriticalSectionEx` is used only for Windows Store builds; the DLL imports only
  `KERNEL32` and `msvcrt`. 2.39.0's Fiber Local Storage (`FlsAlloc`, not on XP) is only under `AS_WINDOWS_USEFLS`,
  which we don't define, so it keeps thread-local storage.
- **2.39.0 changed overload matching**: a variadic function (`?&in ...`) no longer takes a call that a more specific
  overload fits, and now accepts zero arguments - Galactic's lenient masks register a variadic overload beside a
  native's exact one. Also: `1'000'000` number separators, enums with an underlying type, and an extra WORD in
  `asBC_CALLSYS`/`asBC_ALLOC`/`asBC_CallPtr` (so don't count on bytecode saved by 2.38 loading; nothing saves any yet). The engine's new
  `as_callfunc_x64_msvc_clang.S` is assembly, not built (only `.cpp`, and `AS_MAX_PORTABILITY` needs none).
- Built x86 and x64, Debug and Release, no warnings; the DLL's 19 exports are 2.38.0's. A test linking
  `angelscript_static` and `angelscript_addons_static` passed in all four: `asCALL_CDECL` refused, generic natives,
  the string/array/dictionary add-ons, a typed enum and number separators, `add(40, 2)` reaching the exact overload
  and `add()`/`add('one', 2.5, true)` the variadic one, and a line callback `Abort()`ing a `while (true)` inside
  `try`/`catch`. A Release consumer uses the static runtime (`/MT`), as the libraries do.

## miniaudio (`Projects/miniaudio`)

- **0.11.26, stock** (2026-11-02), meant as an audio device backend for Galactic on every platform (Android has
  none yet). `src` is the release unchanged; `miniaudio_static` is its one translation unit, with `miniaudio.h`
  in `include\`. Static only: upstream calls its `MA_DLL` unsupported.
- **Windows keeps miniaudio's run-time linking**, which is what makes it safe on XP: WASAPI, DirectSound and
  WinMM (and `avrt`, `ole32`) are found with `LoadLibrary`, and it falls back to whichever the system has. A
  test program linking it imports only `KERNEL32`, nothing in it newer than XP; on Windows 11 it chose WASAPI.
  Don't define `MA_NO_RUNTIME_LINKING` for Windows.
- **Apple builds `apple/miniaudio.m`**, which only includes `src/miniaudio.c`: iOS needs it compiled as
  Objective-C (`AVAudioSession`). Apple also gets `MA_NO_RUNTIME_LINKING`, because notarization rejects its
  run-time framework loading, so a consumer links `-framework CoreFoundation -framework CoreAudio -framework
  AudioToolbox`, plus `AVFoundation` on iOS. Not yet built on a Mac.
- **Android keeps run-time linking**: AAudio from Android 8, OpenSL ES before. Upstream notes some devices
  where `dlopen("libOpenSLES.so")` fails; the fix there would be `MA_NO_RUNTIME_LINKING` with `-lOpenSLES`
  (and `-laaudio`, which needs API 26). Not yet built for Android.
- Vorbis is not built in (that needs `extras/stb_vorbis.c` or the libvorbis decoder); MP3, FLAC and WAV are.

## Opus (`Projects/opus`)

- **1.6.1, stock** (2026-11-13), for voice chat (the xlive DLL's `IXHVEngine`). `src` is the release tarball
  unchanged (SHA-256 checked against xiph's `SHA256SUMS.txt`); `opus_static`, static only, with `opus.h`,
  `opus_defines.h`, `opus_multistream.h`, `opus_projection.h` and `opus_types.h` in `include\opus\`
  (`#include <opus/opus.h>`, as its own CMake installs them). Built for every target.
- **Built as its CMake's defaults are**: floating point, the float API, `ENABLE_HARDENING`, no custom modes, and
  none of the neural extras in `dnn/` (deep PLC, DRED, OSCE - about 22 MB of the release, kept but not compiled).
  Stack arrays are `USE_ALLOCA` on MSVC, `VAR_ARRAYS` elsewhere (with `HAVE_LRINT`/`HAVE_LRINTF`). No `config.h`:
  the sources include it only under `HAVE_CONFIG_H`.
- **Plain C: no SIMD sources and no run-time CPU detection** (no `OPUS_X86_MAY_HAVE_*`, no `OPUS_HAVE_RTCD`), as
  jpeg, so it runs on any CPU XP does and one Apple compile serves every architecture. Voice at 16 kHz costs next to
  nothing anyway. The library calls nothing outside the C runtime (checked with `dumpbin /symbols`).
- **The source lists are read from the release's own `.mk` files** when premake runs (`opus_sources` in
  premake5.lua: `OPUS_SOURCES`, `OPUS_SOURCES_FLOAT`, `CELT_SOURCES`, `SILK_SOURCES`, `SILK_SOURCES_FLOAT` - what
  its CMake compiles by default), and `PACKAGE_VERSION` from `package_version`, so an update needs no list copied
  by hand; premake stops with an error if one is missing. 137 files for 1.6.1.
- Seen working (Windows x86 and x64, Debug and Release; the Linux, macOS, iOS, Android and FreeBSD fragments are
  generated but not built): 16 kHz mono, `OPUS_APPLICATION_VOIP`, 16 kbit/s with `OPUS_SET_VBR(0)` and 20 ms
  frames gives 40-byte packets every time, each harmonic of a test signal within about 1 dB of the input, and a lost
  packet concealed (`opus_decode(NULL, ...)`). Waveform SNR is only about 3 dB at that rate: SILK keeps how speech
  sounds, not its phase, so don't test it that way.

## SpeexDSP (`Projects/speexdsp`)

- **1.2.1, stock** (2026-11-14), for voice chat's echo cancellation and noise suppression (the xlive DLL). `src` is
  the release tarball unchanged (SHA-256 checked against xiph's `SHA256SUMS.txt`); `speexdsp_static`, static only,
  with `speex_echo.h`, `speex_preprocess.h`, `speex_jitter.h`, `speex_resampler.h`, `speex_buffer.h`,
  `speexdsp_types.h` in `include\speex\` (`#include <speex/speex_echo.h>`, as its own install puts them). Built for
  every target.
- **`speexdsp_config_types.h` is ours** (`Projects/speexdsp/include/speex`, `<stdint.h>` types), as ogg's
  `config_types.h`: the release has only `speexdsp_config_types.h.in`, which configure fills in. `speexdsp_types.h`
  includes it from its own folder, so it is installed beside the others. Keep it unless the `.in` changes.
- **Built as configure's defaults are**: floating point, smallft's FFT (`USE_SMALLFT`; kiss_fft is the fixed-point
  one). No `config.h` (the sources include it only under `HAVE_CONFIG_H`), so its settings are defines in
  premake5.lua: `FLOATING_POINT`, `USE_SMALLFT`, `EXPORT=` (static), `USE_ALLOCA` on MSVC and `VAR_ARRAYS`
  elsewhere. Plain C, as opus: no `USE_SSE`/`USE_NEON`. The source list is `libspeexdsp/Makefile.am`'s
  `libspeexdsp_la_SOURCES`, read when premake runs, plus `smallft.c` (its `$(FFTSRC)`); 9 files for 1.2.1.
- The library calls nothing outside the C runtime (`dumpbin /symbols` on the Debug library; Release's are LTCG
  objects, which show none). Its warnings (`speex_warning`) go to stderr. `speex_fatal`, which `exit`s, is reached
  only from kiss_fft (not built) and the echo canceller's dump files (`DUMP_ECHO_CANCEL_DATA`, not defined).
- Seen working (Windows x86 and x64, Debug and Release, identical results; the other targets' fragments are
  generated but not built), by a scratch test at 24 kHz with 20 ms frames and a 200 ms filter: a voice-like signal's
  echo through a made-up room 71 ms away was 33 dB quieter after the echo canceller alone and 53 dB with the
  preprocessor's residual echo suppression after it; with a near-end voice over the echo, the echo left under it
  went from 1.3 dB to 14.2 dB below it (the near voice kept); the denoiser took steady noise down 14 dB; the
  resampler turned 480 samples at 24 kHz into 320 at 16 kHz with a 1 kHz tone's level unchanged.

## litehtml (`Projects/litehtml`)

- **Upstream master 6293d441 (v0.10 + 55, 2026-11-07), with two patches of ours** (2026-11-08). `src` is
  github.com/litehtml/litehtml as it was copied in, plus the patches below; it was a submodule of the fork
  jack9267/litehtml (upstream 436f49c of 2022 with four patches, and no shared history with upstream). Gumbo is
  upstream's copy inside it (0.14.1). `CMakeLists.txt` beside `src` is the old CMake build's wrapper, not what is
  built. **After an update, put the patches back** (each is its own commit, so `git show` gives it):
  - **`document::restyle()`** (`document.h`/`.cpp`): styles applied again and the render tree rebuilt, for a
    stylesheet given to `root()->apply_stylesheet()` after the document was made - Galactic's HTML view gets
    `@import`ed sheets over the network that way. `media_changed()` does nearly the same but leaves out
    `fix_tables_layout()` (and never clears `m_tabular_elements`, which `restyle()` does before rebuilding).
  - **`draw_text` with the element** (`document_container.h`, `el_text.cpp`, `html_tag.cpp`): a second virtual
    that also takes the element the text is for (the text element, or the list item for its marker), calling the
    original unless overridden, so other containers compile unchanged. Galactic reads its
    `--lucasgui-text-shadow` custom property from it: upstream draws no `text-shadow` and its parser keeps only
    properties it knows, and `--` ones.
- **Gumbo's public headers are only `gumbo.h` and `tag_enum.h`**, installed to `include\gumbo\`: its `src`
  folder also holds internal headers with generic names (`util.h`, `vector.h`, `parser.h`), so it is not copied
  whole. No consumer includes gumbo; litehtml's public headers no longer do either.
- **This version is not source-compatible with the 2022 one** that Galactic's `litehtml_LucasGUI`, ModLauncher
  and GTAC were written against. The old version used wchar, `litehtml::context`, `html_tag::render` and the old
  `document_container`; the fork also changed `draw_text` to take the element (now the overload above) and made
  `fix_tables_layout` public (now inside `restyle()`). Don't install a build with it until they are ported.

## RmlUi (`Projects/RmlUi`) and LunaSVG (`Projects/lunasvg`)

- **RmlUi 6.3, with one patch** (2026-11-14, from 6.2): `Include`, `Source` and `Backends` are the `6.3` tag's
  (github.com/mikke89/RmlUi) as they are - `Source/SVG` too, since 2026-11-24 (below) - except for **the patch,
  `ElementText::GenerateLine`'s word breaking** (2026-11-25, the user's call; marked `Galactic:`). With
  `word-break: break-word`/`break-all`, upstream shortened a word too long for its line one character at a time and
  measured the whole of what was left each time (its own comment: "@performance: Can be made much faster ...
  logarithmic search"; master still has it) - for one line, characters² steps, so a 3,900-character word pasted into
  GTAC's chat line (a textarea with `break-word`) froze the game for minutes. It is a binary search over the word's
  characters now: the same break wherever a longer part is never narrower than a shorter one. Carry it over on an
  update until upstream has its own. `CMakeLists.txt`
  beside them is the old CMake build's wrapper, not what is built. Built by premake5.lua as `rmlui_core_static` (FreeType font engine) and `rmlui_debugger_static`;
  the version string is a define there (`RMLUI_VERSION`), so change it with an update. 6.3 needs C++17 (every
  build here already is) and its custom RTTI is always on: a class of ours derived from an RmlUi one that is
  `rmlui_dynamic_cast` to needs `RMLUI_RTTI_DeclareWithParent`/`RMLUI_RTTI_Define` - nothing does yet.
- **The SVG plugin is in `rmlui_core_static`** (`Source/SVG`, `RMLUI_SVG_PLUGIN`), as RmlUi's own CMake builds
  it, so `<svg src>` and the `svg` decorator work wherever RmlUi does - and **a program linking
  `rmlui_core_static` must link `lunasvg_static` and `plutovg_static` too** (GTAC's client and launcher,
  GalacticSamples' RmlTest). `lunasvg.h` is installed (for the image loader below); plutovg's headers are not.
- **RmlUi's SVGs are drawn by Galactic, not this plugin** (2026-11-24, Lucas's idea, the user's go-ahead): Galactic's
  RmlGUI registers its own `<svg>` element (`CRmlSVGElement`, derived from `Rml::ElementSVG` so the plugin's node handler
  for an SVG written in the document still reaches it) and `svg()` decorator over the plugin's, after `Rml::Initialise`
  (RmlUi's factory replaces an instancer registered under the same name). So the plugin is built as upstream ships it
  and never draws: what used to be patched into its `SVGCache` (the triangles, the base for pictures) is Galactic's.
  It is still built, for its node handler and `Rml::ElementSVG`.
- **An SVG's pictures (`<image href>`) come from the host: a patch to LunaSVG, which an update must
  put back** (2026-11-14, the user's call; RmlUi's half moved to Galactic on 2026-11-24). Upstream LunaSVG decoded a `data:` URI with plutovg's stb_image (not safe
  on untrusted input, and SVGs come from servers) and handed any other href to `fopen` - a server's SVG reading any
  file on the player's disk, past the program's file system. Now:
  - LunaSVG (`lunasvg.h`, `source/lunasvg.cpp`, `source/svgelement.cpp`, each marked `Dependencies`):
    `lunasvg::setImageLoader(fn)`, a function given the href as written and the document's base, returning a
    `Bitmap`; `Document::loadFromData(data, length, base)` keeps the base (`Document::base()`); `<image>` asks the
    loader, and with none set shows nothing. plutovg's image loading is never reached.
  - Galactic's `CRmlSVGElement` passes the base - the SVG's own path for `<svg src>` and the `svg()` decorator, the
    document's URL for an SVG written in the document - so an href is relative to it.
  - Galactic's RmlGUI sets the loader (`LoadSVGImage`, `RmlUi.cpp`): joins with the system interface's `JoinPath`,
    reads through Rml's file interface, decodes with the engine's `CMipLevel::LoadFromImage` (libpng, libjpeg-turbo),
    as an `<img>` is. A host that sets none gets SVGs without pictures.

  (plutovg still scans the system font folder for an SVG's text, `plutovg_font_face_cache_load_sys`: a fixed folder
  the document can't name.)
- **LunaSVG 3.5.0**: `src` is the `v3.5.0` tarball (github.com/sammycage/lunasvg), unchanged but for the patch, with the
  plutovg 1.3.1 it carries in `src/plutovg` (its CMake's `add_subdirectory`) - built from there, not a plutovg of
  its own. Both static (`LUNASVG_BUILD_STATIC`, `PLUTOVG_BUILD_STATIC`; `rmlui_core` defines the first too, or
  `lunasvg.h` declares everything `dllimport`). On Windows plutovg counts references with `Interlocked*` and locks
  its font cache with a critical section (no C11 atomics or threads); its imports are kernel32's file, mapping,
  `FindFirstFileA` and critical-section calls, all on XP. Its stb copies (stb_image's thread-local failure reason
  included - YY-Thunks gives XP implicit TLS) are all `static`; stb_image is still compiled in, only unreached.
- **RmlUi's SVGs were triangles, drawn by the GPU, through a patch here** (2026-11-21 to 2026-11-24, in
  `Source/SVG`): that drawing is Galactic's now (above), pictures by default and the triangles (ThorVG's mesh canvas,
  `thorvg_mesh.h`, below) behind a global switch. `rmlui_core_static` itself no longer needs ThorVG, but LunaSVG does
  (below), so a program with RmlUi still links `thorvg_static` and `libtess2_static`.
- **LunaSVG also draws into a ThorVG scene: a second patch, which an update must put back** (2026-11-21, the user's
  call: SVG as geometry, for drawing it on the GPU later, keeping all the SVG LunaSVG reads). `Canvas` (`graphics.h`,
  `graphics.cpp`) has a scene mode beside its plutovg pixels: `Canvas::createScene` builds a `tvg::Scene` of what the
  renderer draws, and `Document::renderToScene(matrix, w, h)` / `renderToScene(w, h)` (`lunasvg.h`) hand it over as a
  fresh paint. The renderer is untouched but for four `Canvas::create` -> `Canvas::createLike(parent's canvas, ...)`
  (`svgrenderstate.cpp`, two in `svgelement.cpp`, `svgpaintelement.cpp`), so a layer, mask or pattern canvas is of
  its parent's kind. In the scene: a path is a `tvg::Shape` (plutovg's path traversed, so arcs are its cubics) with
  its paint; text is its glyph outlines; a clip is a child scene with that clipper, which drawing goes into until
  `restore()`; a layer is its scene added with its opacity (true group opacity); a clip mask or mask makes a new root
  holding the old one, masked (Alpha, Luma after `convertToLuminanceMask`); a pattern is its tile's scene repeated
  over the shape's extents (at most 4096 tiles), masked by the shape; an image a raw picture (premultiplied ARGB32)
  clipped to its rectangle. **ThorVG does not move a paint's clipper by that paint's own transform**: never give one
  paint both (each pattern tile is an untransformed scene whose clipper and content each carry the tile's matrix).
  **A program linking `lunasvg_static` now links `thorvg_static` too** (GTAC's client and launcher, GalacticSamples'
  RmlTest), or `graphics.obj` leaves ThorVG's symbols unresolved. Forward declarations of ThorVG's types must say
  `struct` (MSVC mangles `class` differently).
  Checked against resvg's test suite (1801 SVGs with reference PNGs, a scratch harness: a test passes with under 1%
  of pixels more than 48 out in a channel), Windows x86 Release; the same suite under cdb with the Debug libraries, no
  assert or exception. LunaSVG's pixels 47%, ThorVG's own SVG loader 42%, LunaSVG as a scene drawn by ThorVG's CPU
  engine 48%: 31 gained (masks 90% against 77%, as group opacity and masks are exact there), 3 lost, of which two are
  patterns whose tiles now sit at fractional pixels (the same picture) and one a radial gradient whose focal point is
  outside its circle (`focal-point-correction`: ThorVG draws that otherwise; moving the focal point onto the circle
  didn't help). ThorVG's own SVG is not used: it lost markers (20 of 72 against 65), `clip-rule`, clip paths and text.

## ThorVG (`Projects/thorvg`)

- **ThorVG 1.1.4** (2026-11-21), for Lottie (vector animations) and as what draws SVG (LunaSVG's scene,
  above), as triangles through an engine of our own (`mesh/`, below) or with its CPU engine where those can't show it
  all. `src` is the release tarball (`thorvg-1.1.4.tar.xz`) but for one patch, which an
  update must put back: **`tvgInitializer.cpp` replaces the global `operator new`/`delete`** (with `tvg::malloc`,
  which is `std::malloc`), unconditionally - harmless in its DLL, but from a static library it took over every
  allocation in a program, and a program with its own (GTAC's client) failed to link (LNK2005). Now under
  `#ifndef TVG_STATIC`, which `thorvg_static` is built with. `thorvg_static`,
  built for the GUI targets. Headers in `include\thorvg\` (`<thorvg/thorvg.h>`, `<thorvg/thorvg_lottie.h>`; the
  second includes the first by name, so they sit together). Consumers define `TVG_STATIC`.
- **`config/config.h` is ours** (meson writes it from `meson_options.txt`): the CPU engine; SVG, Lottie and TrueType
  loaders; partial rendering. **Off**: file IO (`THORVG_FILE_IO_SUPPORT` - nothing it loads reads a path on disk),
  threads (its task scheduler and `std::thread`; drawing is on the main thread), SIMD (AVX2/NEON:
  `tvgSwRasterSimd.cpp` is left out), OpenMP, Lottie expressions (JerryScript, a JavaScript engine for files from
  servers) and logging. Its PNG/JPG decoders are not built (lodepng, a jpgd port, or libpng/TurboJPEG - our
  `jpeg_static` has no TurboJPEG): pictures inside SVG come from the host (LunaSVG's loader), and a Lottie file's
  images are to come from the host the same way (not done yet). The source list is its meson.build files'.
- **On Windows it is built with `<cstdlib>` forced in**: Common.lua's `_MSVC_STL_USE_ABORT_AS_DOOM_FUNCTION` has the
  STL call `::abort`, and `tvgLoaderMgr.cpp` includes `<atomic>` before anything declares it.
- With threads off its locks are no-ops but for one `std::mutex` (`tvgLock.h`, under `__STDCPP_THREADS__`); a
  program's XP support for that comes from YY-Thunks, as for the rest of the STL. Not yet looked at on XP.
- No `assert` in what is built (they are all in the GL/WebGPU engines). Built Win32 and x64, Debug and Release; the
  other targets' fragments generated, not built.
- **`mesh/` is ours: the mesh engine and `tvg::MeshCanvas`** (2026-11-21, `thorvg_mesh.h`, installed beside
  `thorvg.h`), ThorVG's `RenderMethod` drawing into triangle lists a program draws with its own renderer: `MeshBatch`es
  (vertices with a premultiplied colour and a texture coordinate, three indices a triangle, a texture index) and
  `MeshImage`s (premultiplied RGBA, with a key that changes when the pixels do: a picture's is a hash of its pixels
  (2026-11-22), so the same picture drawn again - a canvas's icon, every frame - keeps its texture on the user's side;
  a baked gradient's is a counter). Not in the tarball, so an update
  leaves it alone, but it uses ThorVG's internals (`tvgRender.h`'s `RenderMethod`, `RenderShape`, `Canvas::Impl`):
  check it builds against a new version. Each shape's fill and stroke is an area - libtess2's boundary contours, by its
  fill rule; a stroke is the GL engine's stroker (`tvgMeshStroker.cpp`, its `Stroker` copied and renamed, as the GL
  one needs OpenGL's headers) with its triangles merged - and its clips and the viewport are cut in as it is prepared
  (an empty viewport is an empty clip: ThorVG fast-tracks a clip that way). Masks and a group's opacity come while
  drawing, as compositors: a mask of one-colour shapes (alpha, luma of white or black, inverse, add, subtract,
  intersect, difference) cuts the content's areas; a group's opacity fades it as one picture - exactly where every
  shape is opaque (each less what is over it) or of one colour (non-overlapping pieces each of the colour of what is
  over what there). A draw becomes triangles at the end, its boundary moved half a pixel in and a band added out to
  half a pixel beyond, fading to nothing (the anti-aliasing; a feature thinner than a pixel draws faintly). So a sliver
  (a boundary contour whose area over half its perimeter is under 0.05 px) is left out: a path out and back along
  nearly the same line leaves one, and the band made it a pixel-wide hairline (a canvas iris wipe's arc after rect,
  2026-11-22). A padded
  linear gradient is vertex colours, the triangles cut along each stop (and eight times between stops whose alpha
  differs) and coloured from the side they lie on, so it is exact at any size; radial, conic and repeating ones are a
  texture of the area's bounds, at most 256 a side. **`complete()` is false** for what triangles can't show: a blend
  mode, a scene effect, a mask of varying colour (a gradient mask - a linear one could be done as linear fills are),
  translucent gradients or pictures overlapping in a faded group; the program draws that with a `SwCanvas`. Uses
  `renderer/gpu_engine/tvgGpuCommon.cpp` (dashes, arc segments), so that is built too, and **libtess2: a program
  linking `thorvg_static` links `libtess2_static`**. Checked against resvg's test suite (the harness above, triangles
  filled as a GPU fills them: pixel centres, premultiplied): 843 pass against the CPU scene's 869, and of the 28 the
  CPU passes and it doesn't, 25 report incomplete (gradient masks) and so draw as before; the rest are within a hair
  of the line (two `ex` font sizes, a marker on a rounded rectangle). GalacticSamples' RmlTest's Lottie file is complete
  on every frame (12 batches, about 2700 triangles, 3 ms at 400x400 in Release).

## libtess2 (`Projects/libtess2`)

- **Master at `8dbd6483` (1.0.2 + nine years of fixes), stock** (2026-11-21), to draw SVG and Lottie as triangles
  rather than pixels: ThorVG's mesh engine (`Projects/thorvg/mesh`, above) is built on it, so **a program linking
  `thorvg_static` links `libtess2_static`**. It tessellates outlines into triangles with any fill rule
  (odd, nonzero, positive, negative, abs >= 2), holes and self-intersections, and gives boundary contours too
  (`TESS_BOUNDARY_CONTOURS`, so the abs >= 2 rule intersects two shapes: a clip path). `src` is GitHub's tarball of
  that commit, unchanged (`VERSION`); master over the 1.0.2 tag for the fixes from fuzzing since (NaN guards,
  coordinates outside +-2^23 refused, null and uninitialised reads, a float overflow, a wrong sign test), and
  `tessGetStatus` (out of memory or invalid input). SVGs come from servers.
- `libtess2_static`, built for the GUI targets as LunaSVG is; only `Source/*.c` (`Contrib` is a nanosvg, `Example` and
  `Tests` its own). The header installs as `include\libtess2\tesselator.h` (`<libtess2/tesselator.h>`), the path its
  Bazel build gives. Plain C: the C runtime and `setjmp`/`longjmp` for its errors, nothing else, so it runs on XP. An
  allocator can be passed (`TESSalloc`); none uses `malloc`.
- **Its `assert`s are on in Debug** (`geom.c`, `sweep.c`, `mesh.c`, `priorityq.c`): fuzzing loosened the ones bad input
  reached, but a Debug build fed hostile geometry could still stop in one.
- Seen working (Windows x86, Debug and Release, a scratch test linking the library through the installed header):
  a 512 square with the iris's 20-sided hole, odd rule, 20 triangles covering exactly the square less the polygon;
  a self-intersecting star, nonzero covering its middle pentagon and odd not (the difference exactly that
  pentagon's area); a NaN and a coordinate of 1e30 refused with `TESS_STATUS_INVALID_INPUT`. x64 built, not run;
  the other targets' fragments are generated, not built.
