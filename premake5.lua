-- Dependencies: the vendored third-party libraries, built with premake as an alternative to the
-- CMake build. A single file (no per-project scripts), using the shared jbuild/premake utils.
--
--     premake5 vs2022        (run from the repository root)
--
-- Output mirrors the CMake build so the same consumers link unchanged: each static library lands in
--   Lib\<arch>\<toolset>_static\<Debug|Release>\<name>_static.lib
-- via common_project()'s targetdir - so NO per-library install step is needed, only the headers,
-- which the "headers" project below assembles into include\ the way install_include() did.

include "jbuild/premake/Common.lua"
include "jbuild/premake/Warnings.lua"
include "jbuild/premake/Signing.lua"

-- AFTER Common.lua (overrides its support_winxp()).
include "jbuild/premake/XP.lua"

common_options("v143")
warnings_options()

-- SUPPORT_WINXP links YY-Thunks for the Win32 APIs XP lacks. The CRT is jbuild's default - msvcrt.dll
-- (VC-LTL5) in Release, the static UCRT in Debug - matching the cmake presets' msvcrt default, so the two
-- build systems agree. These are the libraries the XP-targeting engine links.
xp_options { supportWinXP = "on" }

workspace "Dependencies"
	location ".jbuild"
	configurations { "Debug", "Release" }
	platforms (common_platforms())   -- --architecture (x86,x64,arm,arm64 / all); default x86,x64
	warnings "Default"

	-- ORDER IS LOAD-BEARING - see Common.lua. We ARE the dependency tree, so there is no
	-- dependencies_workspace()/galactic_workspace() here.
	common_workspace()
	xp_workspace()
	warnings_workspace()
	signing_workspace()

-- --------------------------------------------------------------------------------------------
-- dep(name, opts) - one vendored static library. Produces <name>_static.lib (the name consumers
-- link), warnings off (third-party), into Lib\ via common_project(). opts:
--   dir          source root under the repo (default "Projects/<name>")
--   lang         "C" (default) or "C++"
--   ext          source extension to glob when `files` is not given (default "c")
--   files        explicit source list (overrides the glob)
--   removefiles  files to drop from the glob (e.g. a standalone main)
--   includedirs  compile include dirs (default { "<dir>/include" })
--   defines      preprocessor defines (all configurations)
--   debugdefines preprocessor defines, Debug only
--   systems      the targets it is built for (os.target(): windows, macosx, ios, android, linux, bsd);
--                every one when not given. Windows builds the solution; the rest are the Makefile's,
--                from the fragments `premake5 --os=<target> jbuildmake` writes (Make/<target>.mk).
local function dep(name, opts)
	opts = opts or {}
	if opts.systems and not table.contains(opts.systems, os.target()) then return end
	local dir = opts.dir or ("Projects/" .. name)

	-- The body shared by the static project and any shared (DLL) variant: sources, includes, defines,
	-- opts.extra(). A shared variant can override or extend the static source list (overrideFiles /
	-- addFiles - some DLLs build extra sources, a .def or an exports stub), and swap the static-only
	-- toggle for the export define: dropDefines removes entries from opts.defines (e.g. SDL2_STATIC,
	-- ASMJIT_STATIC), extraDefines adds the export macro. The shared build keeps every other define
	-- the static has, since those are the library's own build macros, needed by both.
	local function apply_body(overrideFiles, addFiles, extraDefines, dropDefines)
		location ".jbuild/Projects"
		common_project()
		warnings "Off"
		language(opts.lang or "C")

		includedirs(opts.includedirs or { dir .. "/include" })

		local baseFiles = overrideFiles or opts.files
		if baseFiles then
			files(baseFiles)
		else
			files { dir .. "/src/**." .. (opts.ext or "c") }
		end
		if addFiles then files(addFiles) end

		if opts.removefiles then removefiles(opts.removefiles) end

		if opts.defines then
			if dropDefines then
				local keep = {}
				for _, d in ipairs(opts.defines) do
					local drop = false
					for _, x in ipairs(dropDefines) do if d == x then drop = true break end end
					if not drop then keep[#keep + 1] = d end
				end
				defines(keep)
			else
				defines(opts.defines)
			end
		end
		if extraDefines then defines(extraDefines) end

		if opts.debugdefines then
			filter "configurations:Debug"
				defines(opts.debugdefines)
			filter {}
		end

		if opts.buildoptions then buildoptions(opts.buildoptions) end
		if opts.forceincludes then forceincludes(opts.forceincludes) end

		-- opts.extra(): a function run inside the project scope for anything the fields above do not
		-- cover (per-architecture flags, extra filters). It must reset its own filters.
		if opts.extra then opts.extra() end

		filter {}
	end

	-- Static library: project name "<name>_static" (what consumers link); opts.projname overrides it
	-- for the few libraries the tree links under a bare name (litehtml, gumbo).
	project(opts.projname or (name .. "_static"))
		kind "StaticLib"
		apply_body(nil, nil, nil)

	-- Shared (DLL) variant(s), matching the CMake build's new_library_shared. opts.shared is either a
	-- single export define (string) for a DLL built from the same sources as the static, or a list of
	-- specs { name=, defines=, dropdefines=, files=, addfiles=, extra= } for DLLs whose name or
	-- sources diverge from the static (FLAC/FLAC++, crypto/ssl, harfbuzz/harfbuzz-subset,
	-- vorbis/vorbisfile). YY-Thunks, the Windows subsystem and /OPT:REF come from xp_workspace()'s
	-- "not StaticLib" filter automatically. The DLL and its import library land in LINK_LIBRARIES
	-- beside the static libs. Windows' alone: the Makefile builds static libraries.
	if opts.shared and os.target() == "windows" then
		local specs = opts.shared
		if type(specs) == "string" then specs = { { defines = { specs } } } end
		for _, s in ipairs(specs) do
			project(s.name or name)
				kind "SharedLib"
				targetdir (LINK_LIBRARIES)
				apply_body(s.files, s.addfiles, s.defines, s.dropdefines)
				if s.extra then s.extra() end
				filter {}
		end
	end
end

-- "<dir>/<name>.<ext>" for each basename - keeps the long explicit source lists readable.
local function srcs(dir, names, ext)
	ext = ext or "c"
	local t = {}
	for _, n in ipairs(names) do t[#t + 1] = dir .. "/" .. n .. "." .. ext end
	return t
end

-- Where a library is built, for dep()'s systems. GUI: where there is a renderer to draw with.
local WINDOWS = { "windows" }
local GUI     = { "windows", "macosx", "ios", "android" }
local WINDOWS_TARGET = os.target() == "windows"
local IOS_TARGET = os.target() == "ios"
local LINUX_TARGET = os.target() == "linux"
local BSD_TARGET = os.target() == "bsd"
-- Where LibreSSL and curl are built: every target - with a renderer, and on Linux and FreeBSD too - so a program
-- links them statically and runs on a machine without the libssl/libcurl packages.
local TLS = table.join(GUI, { "linux", "bsd" })

-- iOS has no system(); lua's os.execute and squirrel's system lib are its only callers here. A
-- force-included shim turns just those calls into a no-op ("no shell"), leaving everything else - and
-- the vendored source - untouched.
local IOS_NO_SYSTEM = IOS_TARGET and { "jbuild/make/support/ios_compat_shim.h" } or nil

-- --------------------------------------------------------------------------------------------
-- Cross-platform core libraries (the ones not behind if(WIN32) in Projects/CMakeLists.txt).

dep("zlib", { debugdefines = { "ZLIB_DEBUG=1" }, shared = "ZLIB_DLL" })

dep("bzip2", {
	includedirs = { "Projects/bzip2/src" },
	defines     = { "BZIP2_STATIC" },
	shared      = { { defines = { "BUILD_BZIP2_DLL", "BZ_EXPORT" }, dropdefines = { "BZIP2_STATIC" } } },
	files = {
		"Projects/bzip2/src/blocksort.c",
		"Projects/bzip2/src/bzlib.c",
		"Projects/bzip2/src/compress.c",
		"Projects/bzip2/src/crctable.c",
		"Projects/bzip2/src/decompress.c",
		"Projects/bzip2/src/huffman.c",
		"Projects/bzip2/src/randtable.c",
	},
})

-- lzma: Igor Pavlov's LZMA and LZMA2 decoders from the LZMA SDK (public domain), plain C with no assembly
-- (Z7_LZMA_DEC_OPT is its x86-64 asm decoder, not built), so it compiles anywhere, one Apple compile included.
-- Only the two decoders: nothing here packs, reads .7z or .xz, or uses threads. Headers in include\lzma.
-- Static only.
dep("lzma", {
	includedirs = { "Projects/lzma/src/C" },
	files = { "Projects/lzma/src/C/LzmaDec.c", "Projects/lzma/src/C/Lzma2Dec.c" },
})

-- zstd: the library from lib/ (common, compress, decompress, dictBuilder; not legacy or deprecated), as
-- its own CMake builds it, multithreaded compression included - workers start only when a caller sets
-- ZSTD_c_nbWorkers. On Windows that uses Vista's condition variables, which YY-Thunks supplies on XP.
-- The x86_64 assembly decoder is GCC/clang-only, and one Apple compile serves every architecture, so it is
-- off everywhere (ZSTD_DISABLE_ASM; the C decoder is the same one MSVC builds always use). The DLL is
-- zstd.dll with its version .rc.
dep("zstd", {
	includedirs = { "Projects/zstd/src/lib", "Projects/zstd/src/lib/common" },
	defines     = { "ZSTD_MULTITHREAD", "ZSTD_DISABLE_ASM" },
	shared      = { {
		defines  = { "ZSTD_DLL_EXPORT=1" },
		addfiles = { "Projects/zstd/src/build/VS2010/libzstd-dll/libzstd-dll.rc" },
	} },
	files = {
		"Projects/zstd/src/lib/common/*.c",
		"Projects/zstd/src/lib/compress/*.c",
		"Projects/zstd/src/lib/decompress/*.c",
		"Projects/zstd/src/lib/dictBuilder/*.c",
	},
})

-- png needs zlib's headers to compile, and the SSE2 path (x86/x64 both take the Intel branch).
-- The DLL is named libpng16 (CMake's RUNTIME_OUTPUT_NAME), keeping png.lib as its import library,
-- and compiles the version .rc. It links zlib's import library. Elsewhere pure C (no SSE/NEON
-- sources), so one compile works on any architecture, a universal arm64 + x86_64 Apple build included;
-- the optimisations are off by libpng's own documented macros.
local PNG_SOURCES = srcs("Projects/png/src", {
	"png", "pngerror", "pngget", "pngmem", "pngpread", "pngread", "pngrio", "pngrtran", "pngrutil",
	"pngset", "pngtrans", "pngwio", "pngwrite", "pngwtran", "pngwutil" })
if WINDOWS_TARGET then
	PNG_SOURCES[#PNG_SOURCES + 1] = "Projects/png/src/intel/intel_init.c"
	PNG_SOURCES[#PNG_SOURCES + 1] = "Projects/png/src/intel/filter_sse2_intrinsics.c"
end

dep("png", {
	includedirs = { "Projects/png/include", "Projects/png/src", "Projects/zlib/include" },
	defines     = WINDOWS_TARGET and { "PNG_INTEL_SSE_OPT=1" } or { "PNG_INTEL_SSE_OPT=0", "PNG_ARM_NEON_OPT=0" },
	shared = { {
		defines  = { "PNG_BUILD_DLL", "PNG_DLL" },
		addfiles = { "Projects/png/src/scripts/pngwin.rc" },
		extra    = function()
			targetname "libpng16"   -- DLL base name; targetsuffix still adds _d in Debug
			implibname "png"        -- consumers link png.lib (import library keeps the target name)
			links { "zlib" }
		end,
	} },
	files = PNG_SOURCES,
})

dep("tinyxml", { lang = "C++", ext = "cpp" })

dep("lua53", { dir = "Projects/lua5.3", shared = "LUA_BUILD_AS_DLL", forceincludes = IOS_NO_SYSTEM,
	removefiles = { "Projects/lua5.3/src/lua.c", "Projects/lua5.3/src/luac.c" } })

dep("lua54", { dir = "Projects/lua5.4", shared = "LUA_BUILD_AS_DLL", forceincludes = IOS_NO_SYSTEM,
	removefiles = { "Projects/lua5.4/src/lua.c", "Projects/lua5.4/src/luac.c" } })

-- squirrel/sqstdlib: UNICODE/_UNICODE already come from common_workspace()'s characterset "Unicode".
dep("squirrel", { lang = "C++", ext = "cpp" })
dep("sqstdlib", { lang = "C++", ext = "cpp", forceincludes = IOS_NO_SYSTEM,
	includedirs = { "Projects/sqstdlib/include", "Projects/squirrel/include" } })

-- angelscript: the engine, AS_MAX_PORTABILITY everywhere - native functions are registered through the
-- generic calling convention only, so none of the per-platform assembly (as_callfunc_*.asm/.S) is needed
-- and one build serves every target. A consumer defines it too: registering a native any other way is
-- refused at run time. The DLL is angelscript.dll (ANGELSCRIPT_EXPORT; a consumer of it defines
-- ANGELSCRIPT_DLL_LIBRARY_IMPORT).
dep("angelscript", { lang = "C++",
	includedirs = { "Projects/angelscript/src/angelscript/include" },
	defines     = { "AS_MAX_PORTABILITY" },
	shared      = "ANGELSCRIPT_EXPORT",
	files       = { "Projects/angelscript/src/angelscript/source/*.cpp" } })
-- angelscript_addons: the SDK's add-ons a host registers (string, array, dictionary, any, handle, weakref,
-- math, grid, datetime, serializer, helper, context manager, and the builder for #include and metadata),
-- each with its generic wrappers under AS_MAX_PORTABILITY. Static only: they export nothing, and work
-- with the static library or the DLL alike. Left out: scriptfile (scripts reading and writing files
-- directly), scriptsocket (Windows sockets) and debugger (a console debugger on stdin/stdout).
local ANGELSCRIPT_ADDONS = { "contextmgr", "datetime", "scriptany", "scriptarray", "scriptbuilder",
	"scriptdictionary", "scriptgrid", "scripthandle", "scripthelper", "scriptmath", "scriptstdstring",
	"serializer", "weakref" }
local ANGELSCRIPT_ADDON_FILES = {}
for _, a in ipairs(ANGELSCRIPT_ADDONS) do
	ANGELSCRIPT_ADDON_FILES[#ANGELSCRIPT_ADDON_FILES + 1] = "Projects/angelscript/src/add_on/" .. a .. "/*.cpp"
end
dep("angelscript_addons", { lang = "C++", dir = "Projects/angelscript",
	includedirs = { "Projects/angelscript/src/angelscript/include" },
	defines     = { "AS_MAX_PORTABILITY" },
	files       = ANGELSCRIPT_ADDON_FILES })

-- miniaudio: one translation unit, static only (its MA_DLL is unsupported upstream). Windows keeps its run-time
-- linking: WASAPI, DirectSound and WinMM are found with LoadLibrary, so the library imports nothing XP lacks
-- and falls back to whichever backend the system has. Apple compiles it as Objective-C (iOS needs it for
-- AVAudioSession) through apple/miniaudio.m, with MA_NO_RUNTIME_LINKING as notarization wants - a consumer
-- links CoreFoundation, CoreAudio and AudioToolbox (and AVFoundation on iOS). Android keeps run-time linking:
-- AAudio from Android 8, OpenSL ES before it.
local APPLE_TARGET = os.target() == "macosx" or os.target() == "ios"
dep("miniaudio", {
	includedirs = { "Projects/miniaudio/src" },
	defines     = APPLE_TARGET and { "MA_NO_RUNTIME_LINKING" } or nil,
	files       = { APPLE_TARGET and "Projects/miniaudio/apple/miniaudio.m" or "Projects/miniaudio/src/miniaudio.c" } })

-- opus: the codec as its own CMake builds it by default - floating point, the float API, hardening, no custom
-- modes and none of the neural extras (dnn/: deep PLC, DRED, OSCE). Plain C: no SIMD sources and no run-time
-- CPU detection (no OPUS_X86_MAY_HAVE_*/OPUS_HAVE_RTCD), so it runs on any CPU XP does and one Apple compile
-- serves every architecture. Stack arrays are alloca on MSVC and C99 arrays elsewhere. No config.h: the
-- sources include it only under HAVE_CONFIG_H. The lists are read from the release's own .mk files (as its
-- CMake does, cmake/OpusSources.cmake), so an update brings them with it. Static only.
local function opus_sources(mk, var)
	-- "VAR = \", then one file a line, each but the last ending in "\"
	local text = io.readfile(path.join(_SCRIPT_DIR, "Projects/opus/src", mk)) or ""
	local t, inside = {}, false
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		line = line:gsub("\r$", "")
		if not inside then
			inside = line:match("^" .. var .. "%s*=") ~= nil
		else
			local f = line:match("^%s*(%S+%.c)")
			if f then t[#t + 1] = "Projects/opus/src/" .. f end
			if not line:match("\\%s*$") then break end
		end
	end
	if #t == 0 then error("opus: no " .. var .. " in " .. mk) end
	return t
end
-- opus_get_version_string() says "libopus " PACKAGE_VERSION, which CMake reads from the release's package_version
local OPUS_VERSION = (io.readfile(path.join(_SCRIPT_DIR, "Projects/opus/src/package_version")) or "")
	:match('PACKAGE_VERSION="([^"]+)"')
if not OPUS_VERSION then error("opus: no PACKAGE_VERSION in package_version") end
dep("opus", {
	includedirs = { "Projects/opus/src/include", "Projects/opus/src", "Projects/opus/src/celt",
		"Projects/opus/src/silk", "Projects/opus/src/silk/float", "Projects/opus/src/dnn" },
	defines     = table.join({ "OPUS_BUILD", "ENABLE_HARDENING", 'PACKAGE_VERSION="' .. OPUS_VERSION .. '"' },
		WINDOWS_TARGET and { "USE_ALLOCA" } or { "VAR_ARRAYS", "HAVE_LRINT", "HAVE_LRINTF" }),
	files       = table.join(
		opus_sources("opus_sources.mk", "OPUS_SOURCES"), opus_sources("opus_sources.mk", "OPUS_SOURCES_FLOAT"),
		opus_sources("celt_sources.mk", "CELT_SOURCES"),
		opus_sources("silk_sources.mk", "SILK_SOURCES"), opus_sources("silk_sources.mk", "SILK_SOURCES_FLOAT")) })

-- speexdsp: the echo canceller, preprocessor (noise suppression, AGC, residual echo), jitter buffer and resampler,
-- as configure builds them by default: floating point with smallft's FFT. Plain C, as opus: no USE_SSE/USE_NEON. No
-- config.h (the sources include it only under HAVE_CONFIG_H), so its few settings are defines here: EXPORT empty
-- (static), alloca on MSVC and C99 arrays elsewhere. speexdsp_config_types.h, which configure writes from
-- speexdsp_config_types.h.in, is ours, in Projects/speexdsp/include/speex. The list is the release's Makefile.am's
-- libspeexdsp_la_SOURCES, read when premake runs, plus smallft.c (its $(FFTSRC) for the default FFT). Static only.
local function speexdsp_sources()
	local text = io.readfile(path.join(_SCRIPT_DIR, "Projects/speexdsp/src/libspeexdsp/Makefile.am")) or ""
	local line = text:match("libspeexdsp_la_SOURCES%s*=%s*([^\r\n]*)")
	if not line then error("speexdsp: no libspeexdsp_la_SOURCES in Makefile.am") end
	local t = {}
	for f in line:gmatch("(%S+%.c)") do t[#t + 1] = "Projects/speexdsp/src/libspeexdsp/" .. f end
	t[#t + 1] = "Projects/speexdsp/src/libspeexdsp/smallft.c"
	return t
end
dep("speexdsp", {
	includedirs = { "Projects/speexdsp/include/speex", "Projects/speexdsp/src/include" },
	defines     = table.join({ "FLOATING_POINT", "USE_SMALLFT", "EXPORT=" },
		WINDOWS_TARGET and { "USE_ALLOCA" } or { "VAR_ARRAYS" }),
	files       = speexdsp_sources() })

-- mongoose6: 64 KB per socket read/write and of a served file kept queued, where mongoose's defaults are
-- 1460 and 1024 - one TCP segment per connection per mg_mgr_poll() held HTTP file serving to about 23 KB/s
-- against a server loop that sleeps between polls. Used only inside mongoose.c, so consumers need not match.
dep("mongoose6", { includedirs = { "Projects/mongoose6/include/mongoose6" },
	defines = { "MG_TCP_IO_SIZE=65536", "MG_MAX_HTTP_SEND_MBUF=65536" } })
-- mongoose7: MG_IO_SIZE is the step its buffers grow and round by, and how much of a served file static_cb
-- keeps queued. 7.23's default is 16 KB (7.1's was 512, and queued twice that); 32 KB a file at a time.
-- Used only inside mongoose.c.
-- TLS is its OpenSSL backend (MG_TLS_OPENSSL) on our LibreSSL, on every target, as curl's: a program linking it links
-- ssl_static and crypto_static. Only mongoose.c needs MG_TLS: what mongoose.h declares for a consumer (mg_tls_opts,
-- mg_tls_init) is the same with any backend, and struct mg_tls is reached only through the connection's pointer.
dep("mongoose7", { includedirs = { "Projects/mongoose7/include/mongoose7", "Projects/libressl/src/include" },
	defines = { "MG_IO_SIZE=32768", "MG_TLS=MG_TLS_OPENSSL" } })

-- sqlite: one translation unit. The version .rc is for the DLL only (RC_VERONLY gates it); a static
-- lib needs neither.
dep("sqlite3", { dir = "Projects/sqlite", files = { "Projects/sqlite/src/sqlite3.c" },
	shared = { {
		defines  = { "SQLITE_API=__declspec(dllexport)", "RC_VERONLY" },
		addfiles = { "Projects/sqlite/src/sqlite3.rc" },
	} } })

dep("enet", {
	includedirs = { "Projects/enet/src/include" },
	defines     = { "ENET_BUILDING_LIB", "HAS_SOCKLEN_T" },
	shared      = "ENET_DLL",
})

dep("RakNet", {
	lang        = "C++",
	includedirs = { "Projects/RakNet/src/DependentExtensions", "Projects/RakNet/src/Source" },
	defines     = { "_RAKNET_LIB" },
	shared      = { { defines = { "_RAKNET_DLL" }, dropdefines = { "_RAKNET_LIB" } } },
	files       = { "Projects/RakNet/src/Source/*.cpp", "Projects/RakNet/src/Source/*.h" },
})

-- --------------------------------------------------------------------------------------------
-- Media + font + misc libraries (the if(WIN32) set in Projects/CMakeLists.txt). This premake build
-- is Windows-only, so no per-library platform guard is needed - the Linux build is the Makefile.


-- ogg exports through a .def (no __declspec in the headers), and the DLL is named libogg (CMake's
-- prefix_lib), keeping ogg.lib as the import library. The .def is Projects/ogg/ogg.def, not the release's
-- src/win32/ogg.def: that one says "LIBRARY ogg", so ogg.lib named ogg.dll and every DLL linking it (FLAC,
-- vorbis, vorbisfile, theora) imported a file that doesn't exist. Ours has a bare LIBRARY - the linker then
-- names the DLL it builds - and the same exports; compare them with the release's on an update.
-- ogg's os_types.h names the <stdint.h> types on Apple without including it, hence the forced include -
-- in vorbis too, which includes it.
local OGG_FORCEINCLUDES = not WINDOWS_TARGET and { "stdint.h" } or nil
dep("ogg", {
	includedirs = { "Projects/ogg/include", "Projects/ogg/src/include" },
	forceincludes = OGG_FORCEINCLUDES,
	files       = { "Projects/ogg/src/src/**.c" },
	shared = { { extra = function()
		targetname "libogg"
		implibname "ogg"
		linkoptions { '/DEF:"$(SolutionDir)..\\Projects\\ogg\\ogg.def"' }
	end } },
})

dep("vorbis", {
	includedirs = { "Projects/vorbis/src/include", "Projects/vorbis/src/lib",
		"Projects/ogg/include", "Projects/ogg/src/include" },
	forceincludes = OGG_FORCEINCLUDES,
	-- Exports through its checked-in .def, as ogg (no __declspec in the headers).
	shared = { { defines = { "LIBVORBIS_EXPORTS" }, extra = function()
		links { "ogg" }
		linkoptions { '/DEF:"$(SolutionDir)..\\Projects\\vorbis\\src\\win32\\vorbis.def"' }
	end } },
	files = srcs("Projects/vorbis/src/lib", {
		"analysis", "bitrate", "block", "codebook", "envelope", "floor0", "floor1", "info",
		"lookup", "lpc", "lsp", "mapping0", "mdct", "psy", "registry", "res0", "sharedbook",
		"smallft", "synthesis", "vorbisenc", "window" }),
})

dep("vorbisfile", {
	includedirs = { "Projects/vorbis/src/include", "Projects/vorbis/src/lib",
		"Projects/ogg/include", "Projects/ogg/src/include" },
	forceincludes = OGG_FORCEINCLUDES,
	shared = { { defines = { "LIBVORBISFILE_EXPORTS" }, extra = function()
		links { "ogg", "vorbis" }
		linkoptions { '/DEF:"$(SolutionDir)..\\Projects\\vorbis\\src\\win32\\vorbisfile.def"' }
	end } },
	files = { "Projects/vorbis/src/lib/vorbisfile.c" },
})

-- theora: the sources of the release's own win32/VS2010/libtheora project - decoder and encoder in one library (not
-- lib/encoder_disabled.c, its stubs for a build without the encoder, which that project excludes too) - but plain C
-- on every target: no OC_X86_ASM, which that project sets on Win32. Its x86_vc MMX code (MSVC inline asm) decodes
-- wrongly with v143 - every frame of Firefox's A4.ogv hashed differently from the C build, and FFmpeg's decoder agrees
-- with the C one, bit for bit (1.2.0, 2026-11-13) - so x86_vc/*.c are listed but compile to nothing.
-- libtheora.def (ours) exports the 56 functions of the release's win32/xmingw32/libtheoradec-all.def and
-- libtheoraenc-all.def together; check it against them on an update.
dep("theora", {
	systems = WINDOWS,
	includedirs = { "Projects/theora/src/include", "Projects/theora/src/lib",
		"Projects/ogg/include", "Projects/ogg/src/include" },
	shared = { { defines = { "LIBTHEORA_EXPORTS" }, extra = function()
		links { "ogg" }
		linkoptions { '/DEF:"$(SolutionDir)..\\Projects\\theora\\libtheora.def"' }
	end } },
	files = (function()
		local t = srcs("Projects/theora/src/lib", {
			"analyze", "encapiwrapper", "encfrag", "encinfo", "encode", "enquant", "fdct",
			"huffenc", "mathops", "mcenc", "rate", "tokenize", "apiwrapper", "bitpack",
			"decapiwrapper", "decinfo", "decode", "dequant", "fragment", "huffdec", "idct", "info",
			"internal", "quant", "state" })
		-- x86_vc: the MMX code and CPU detection, #if-guarded on OC_X86_ASM (not defined - see above).
		for _, f in ipairs(srcs("Projects/theora/src/lib/x86_vc", {
			"x86cpu", "mmxencfrag", "mmxfdct", "x86enc", "mmxfrag", "mmxidct", "mmxstate", "x86state" })) do
			t[#t + 1] = f
		end
		return t
	end)(),
})

dep("freetype", {
	defines      = { "FT2_BUILD_LIBRARY" },
	debugdefines = { "FT_DEBUG_LEVEL_ERROR", "FT_DEBUG_LEVEL_TRACE" },
	-- Elsewhere bzip2's header too: SYSTEM_ZLIB and the bzip2 module are on in its ftoption.h.
	includedirs  = WINDOWS_TARGET and { "Projects/freetype/include", "Projects/png/include", "Projects/zlib/include" }
		or { "Projects/freetype/include", "Projects/zlib/include", "Projects/png/include", "Projects/bzip2/src" },
	-- CMake shared adds DLL_EXPORT to FT2_BUILD_LIBRARY; the DLL links png + zlib.
	shared       = { { defines = { "DLL_EXPORT" }, extra = function() links { "png", "zlib" } end } },
	files = (function()
		local t = srcs("Projects/freetype/src", {
			"autofit/autofit", "base/ftbase", "base/ftbbox", "base/ftbdf", "base/ftbitmap",
			"base/ftcid", "base/ftfstype", "base/ftgasp", "base/ftglyph", "base/ftgxval",
			"base/ftinit", "base/ftmm", "base/ftotval", "base/ftpatent", "base/ftpfr",
			"base/ftstroke", "base/ftsynth", "base/fttype1", "base/ftwinfnt", "bdf/bdf",
			"bzip2/ftbzip2", "cache/ftcache", "cff/cff", "cid/type1cid", "gzip/ftgzip", "hvf/hvf",
			"lzw/ftlzw", "pcf/pcf", "pfr/pfr", "psaux/psaux", "pshinter/pshinter",
			"psnames/psnames", "raster/raster", "sdf/sdf", "sfnt/sfnt", "smooth/smooth",
			"svg/svg", "truetype/truetype", "type1/type1", "type42/type42", "winfonts/winfnt" })
		-- The system and debug backends: Windows' own, else the portable ones in src/base.
		local backend = WINDOWS_TARGET and "Projects/freetype/builds/windows/" or "Projects/freetype/src/base/"
		t[#t + 1] = backend .. "ftsystem.c"
		t[#t + 1] = backend .. "ftdebug.c"
		return t
	end)(),
})

-- harfbuzz: Projects/harfbuzz/src is the release's src folder alone. The library is its amalgamated harfbuzz.cc, with FreeType (HAVE_FREETYPE);
-- the other backends in it (GDI, DirectWrite, Uniscribe, CoreText, glib, Graphite2, wasm) compile to nothing
-- without their HAVE_*. Subset is its own library, from meson's hb_subset_sources, read from src/meson.build -
-- not harfbuzz-subset.cc, which despite its name holds most of libharfbuzz too. meson's list repeats a few of
-- libharfbuzz's files (hb-static, hb-number, the CFF tables, VARC): its libraries keep their objects apart, but
-- ours is one amalgamated object, so a static harfbuzz-subset with them could not be linked beside
-- harfbuzz_static (LNK2005). The static one leaves out whatever harfbuzz.cc includes - a program links both - and
-- the DLL keeps meson's whole list, as harfbuzz.dll exports none of those internals.
local function harfbuzz_meson_sources(var)
	local text = io.readfile(path.join(_SCRIPT_DIR, "Projects/harfbuzz/src/meson.build")) or ""
	local block = text:match(var .. "%s*=%s*files%((.-)%)")
	if not block then error("harfbuzz: no " .. var .. " in src/meson.build") end
	local t = {}
	for f in block:gmatch("'([^']+%.cc)'") do t[#t + 1] = f end
	return t
end
local function harfbuzz_paths(list)
	local t = {}
	for _, f in ipairs(list) do t[#t + 1] = "Projects/harfbuzz/src/" .. f end
	return t
end
local HARFBUZZ_SUBSET_SOURCES = harfbuzz_meson_sources("hb_subset_sources")
local HARFBUZZ_SUBSET_ONLY = (function()
	local inCore = {}
	for f in (io.readfile(path.join(_SCRIPT_DIR, "Projects/harfbuzz/src/harfbuzz.cc")) or ""):gmatch('#include "([^"]+%.cc)"') do
		inCore[f] = true
	end
	local t = {}
	for _, f in ipairs(HARFBUZZ_SUBSET_SOURCES) do if not inCore[f] then t[#t + 1] = f end end
	if #t == 0 or #t == #HARFBUZZ_SUBSET_SOURCES then error("harfbuzz: could not split the subset sources from harfbuzz.cc's") end
	return t
end)()
-- /bigobj and /utf-8, as harfbuzz's own meson and CMake builds give MSVC (C1128 on x64 Debug without /bigobj).
local HARFBUZZ_MSVC_OPTIONS = { "/bigobj", "/utf-8" }
dep("harfbuzz", {
	systems = WINDOWS,
	lang        = "C++",
	defines     = { "HAVE_FREETYPE=1" },
	buildoptions = HARFBUZZ_MSVC_OPTIONS,
	includedirs = { "Projects/harfbuzz/src", "Projects/freetype/include" },
	shared      = { { defines = { "HB_DLL_EXPORT" }, extra = function() links { "zlib", "freetype" } end } },
	files       = { "Projects/harfbuzz/src/harfbuzz.cc" },
})

dep("harfbuzz-subset", {
	systems = WINDOWS,
	lang        = "C++",
	defines     = { "HAVE_FREETYPE=1" },
	buildoptions = HARFBUZZ_MSVC_OPTIONS,
	includedirs = { "Projects/harfbuzz/src", "Projects/freetype/include" },
	shared      = { { defines = { "HB_DLL_EXPORT" }, files = harfbuzz_paths(HARFBUZZ_SUBSET_SOURCES),
		extra = function() links { "harfbuzz", "zlib", "freetype" } end } },
	files = harfbuzz_paths(HARFBUZZ_SUBSET_ONLY),
})

dep("glew", {
	systems = WINDOWS,
	defines = { "GLEW_EXPORTS", "GLEW_STATIC", "GLEW_BUILD" },
	files   = { "Projects/glew/src/glew.c" },
})

-- jpeg: libjpeg-turbo, plain C - no SIMD and so no NASM, which keeps it running on Windows XP and lets one
-- compile serve every architecture. The source list is the release's own CMakeLists.txt's JPEG_SOURCES,
-- with arithmetic coding (jaricom/jcarith/jdarith); after an update, take it again from there. Since 3.0
-- the library handles 8-, 12- and 16-bit samples by compiling some files once per precision: the
-- release's src/wrapper/<name>-<bits>.c files do that (each defines BITS_IN_JSAMPLE and includes the
-- file). jconfig.h (public, in include) and jconfigint.h/jversion.h (config) are written by hand from the
-- release's .in templates for every target. No TurboJPEG API and no tools.
local JPEG_WRAPPED = {
	{ "jcapistd", 8, 12, 16 }, { "jccoefct", 8, 12 }, { "jccolor", 8, 12, 16 }, { "jcdctmgr", 8, 12 },
	{ "jcdiffct", 8, 12, 16 }, { "jclossls", 8, 12, 16 }, { "jcmainct", 8, 12, 16 },
	{ "jcprepct", 8, 12, 16 }, { "jcsample", 8, 12, 16 }, { "jdapistd", 8, 12, 16 },
	{ "jdcoefct", 8, 12 }, { "jdcolor", 8, 12, 16 }, { "jddctmgr", 8, 12 }, { "jddiffct", 8, 12, 16 },
	{ "jdlossls", 8, 12, 16 }, { "jdmainct", 8, 12, 16 }, { "jdmerge", 8, 12 },
	{ "jdpostct", 8, 12, 16 }, { "jdsample", 8, 12, 16 }, { "jfdctfst", 8, 12 }, { "jfdctint", 8, 12 },
	{ "jidctflt", 8, 12 }, { "jidctfst", 8, 12 }, { "jidctint", 8, 12 }, { "jidctred", 8, 12 },
	{ "jquant1", 8, 12 }, { "jquant2", 8, 12 }, { "jutils", 8, 12, 16 },
}
local JPEG_SOURCES = srcs("Projects/jpeg/src/src", {
	"jcapimin", "jchuff", "jcicc", "jcinit", "jclhuff", "jcmarker", "jcmaster", "jcomapi", "jcparam",
	"jcphuff", "jctrans", "jdapimin", "jdatadst", "jdatasrc", "jdhuff", "jdicc", "jdinput", "jdlhuff",
	"jdmarker", "jdmaster", "jdphuff", "jdtrans", "jerror", "jfdctflt", "jmemmgr", "jmemnobs",
	"jpeg_nbits", "jaricom", "jcarith", "jdarith" })
for _, w in ipairs(JPEG_WRAPPED) do
	for i = 2, #w do
		JPEG_SOURCES[#JPEG_SOURCES + 1] = "Projects/jpeg/src/src/wrapper/" .. w[1] .. "-" .. w[i] .. ".c"
	end
end

dep("jpeg", {
	includedirs = { "Projects/jpeg/include", "Projects/jpeg/config", "Projects/jpeg/src/src" },
	files = JPEG_SOURCES,
})

-- pcre2: the 8-bit library, with Unicode and no JIT (config.h, made by the release's CMake - Dependencies' CLAUDE.md
-- says how). The sources are CMakeLists.txt's PCRE2_SOURCES, read from it, with its pcre2_chartables.c (which CMake
-- copies from src/pcre2_chartables.c.dist) ours beside config.h, as is include/pcre2.h (src/pcre2.h.generic).
local PCRE2_SOURCES = (function()
	local text = io.readfile(path.join(_SCRIPT_DIR, "Projects/pcre2/src/CMakeLists.txt")) or ""
	local block = text:match("set%(%s*PCRE2_SOURCES%s*\n(.-)\n%s*%)")
	if not block then error("pcre2: no PCRE2_SOURCES in CMakeLists.txt") end
	local t = {}
	for line in block:gmatch("[^\n]+") do
		local f = line:match("^%s*src/([%w_]+%.c)%s*$")
		if f then t[#t + 1] = "Projects/pcre2/src/src/" .. f end
	end
	t[#t + 1] = "Projects/pcre2/pcre2_chartables.c"
	return t
end)()
dep("pcre2-8", {
	systems = WINDOWS,
	defines     = { "PCRE2_CODE_UNIT_WIDTH=8", "HAVE_CONFIG_H", "PCRE2_STATIC", "_CRT_SECURE_NO_WARNINGS" },
	includedirs = { "Projects/pcre2", "Projects/pcre2/include", "Projects/pcre2/src/src" },
	shared      = { { defines = { "pcre2_8_EXPORTS" }, dropdefines = { "PCRE2_STATIC" } } },
	files       = PCRE2_SOURCES,
})

-- MinHook exports through its checked-in .def; the DLL also compiles its version .rc.
dep("MinHook", {
	systems = WINDOWS,
	shared = { {
		addfiles = { "Projects/MinHook/dll_resources/MinHook.rc" },
		extra = function()
			linkoptions { '/DEF:"$(SolutionDir)..\\Projects\\MinHook\\dll_resources\\MinHook.def"' }
		end,
	} },
})

dep("asmjit", {
	systems = WINDOWS,
	lang        = "C++",
	defines     = { "ASMJIT_STATIC" },
	includedirs = { "Projects/asmjit/src/src" },
	shared      = { { defines = { "ASMJIT_EXPORTS" }, dropdefines = { "ASMJIT_STATIC" } } },
	files       = { "Projects/asmjit/src/src/**.cpp" },
})

dep("discord-rpc", {
	systems = WINDOWS,
	lang        = "C++",
	defines     = { "DISCORD_BUILDING_SDK" },
	includedirs = { "Projects/discord-rpc/src/include", "Projects/rapidjson/include" },
	files       = { "Projects/discord-rpc/src/src/**.cpp" },
	removefiles = {
		"Projects/discord-rpc/src/src/dllmain.cpp",
		"Projects/discord-rpc/src/src/*_unix.cpp",
		"Projects/discord-rpc/src/src/*_linux.cpp",
	},
})

-- libzip: as its own CMake builds it for Windows with zlib and nothing else - no bzip2, lzma or zstd, and no
-- crypto backend, so no WinZip AES (the Windows one is BCrypt, Vista's). The sources are lib/CMakeLists.txt's
-- ZIP_SOURCES, read from it, plus its if(WIN32) branch's (named here) and zip_err_str.c, which its CMake makes
-- from zip.h and zipint.h at build time - ours, made by that CMake, beside config.h and zipconf.h (both made by it
-- too; Dependencies' CLAUDE.md says how). CryptGenRandom and GetSecurityInfo: a consumer links advapi32.
local LIBZIP_SOURCES = (function()
	local text = io.readfile(path.join(_SCRIPT_DIR, "Projects/libzip/src/lib/CMakeLists.txt")) or ""
	local block = text:match("set%(ZIP_SOURCES%s*\n(.-)\n%s*%)")
	if not block then error("libzip: no ZIP_SOURCES in lib/CMakeLists.txt") end
	local t = {}
	for line in block:gmatch("[^\n]+") do
		local f = line:match("^%s*([%w_%-]+%.c)%s*$")
		if f then t[#t + 1] = "Projects/libzip/src/lib/" .. f end
	end
	for _, f in ipairs({ "zip_source_file_win32.c", "zip_source_file_win32_named.c", "zip_source_file_win32_utf16.c",
		"zip_source_file_win32_utf8.c", "zip_source_file_win32_ansi.c", "zip_random_win32.c" }) do
		t[#t + 1] = "Projects/libzip/src/lib/" .. f
	end
	t[#t + 1] = "Projects/libzip/zip_err_str.c"
	return t
end)()
dep("zip", {
	systems = WINDOWS,
	defines     = { "ZIP_STATIC", "HAVE_CONFIG_H", "WIN32_LEAN_AND_MEAN" },
	includedirs = { "Projects/libzip", "Projects/libzip/src/lib", "Projects/zlib/include" },
	files       = LIBZIP_SOURCES,
})

-- SDL2: no config generation needed on Windows - the shipped SDL_config.h selects
-- SDL_config_windows.h on __WIN32__. Source root is src/src/; the general subsystem globs plus the
-- Windows backends, matching SDL/CMakeLists.txt. The EXTRA_LIBS (dinput8, ole32, ...) are the DLL's
-- link, which a consumer of the static lib provides itself.
-- On macOS SDL needs no configure either - SDL_config.h selects SDL_config_macosx.h. The cross-platform
-- core (NOT the blanket render/*/*.c, which would pull in Direct3D) plus the Cocoa / CoreAudio / Metal /
-- IOKit backends (.m is Objective-C). A consumer links the usual frameworks (jbuild/make/galactic.mk).
-- SDL_config_macosx.h enables EGL (for ANGLE). Since 2.32 SDL asks #ifdef SDL_VIDEO_OPENGL_EGL, so it can't be
-- switched off by defining it 0: it is built as SDL's own CMake builds it, with its bundled Khronos headers. SDL
-- loads libEGL only if a program asks for OpenGL ES. The GLES2 renderer still asks #if, so =0 keeps it out.
dep("SDL2", {
	systems     = { "macosx" },
	dir         = "Projects/SDL",
	defines     = { "SDL2_BUILDING", "SDL2_STATIC", "HAVE_LIBC", "SDL_VIDEO_RENDER_OGL_ES2=0" },
	includedirs = { "Projects/SDL/src/include", "Projects/SDL/src/src/video/khronos" },
	files = srcs("Projects/SDL/src/src", {
		"*", "atomic/*", "audio/*", "cpuinfo/*", "dynapi/*", "events/*", "file/*", "haptic/*", "hidapi/*",
		"joystick/*", "libm/*", "locale/*", "misc/*", "power/*", "render/*", "sensor/*", "stdlib/*",
		"thread/*", "timer/*", "video/*", "video/yuv2rgb/*", "audio/dummy/*", "audio/disk/*",
		"joystick/virtual/*", "video/dummy/*", "video/offscreen/*", "sensor/dummy/*", "render/opengl/*",
		"render/software/*", "joystick/darwin/*", "joystick/hidapi/*", "haptic/darwin/*",
		"power/macosx/*", "timer/unix/*", "loadso/dlopen/*", "thread/pthread/*", "core/unix/*",
		"hidapi/mac/*" }),
	extra = function()
		files(srcs("Projects/SDL/src/src", {
			"audio/coreaudio/*", "video/cocoa/*", "render/metal/*", "joystick/iphoneos/*", "file/cocoa/*",
			"filesystem/cocoa/*", "locale/macosx/*", "misc/macosx/*" }, "m"))
	end,
})

dep("SDL2", {
	systems     = WINDOWS,
	dir         = "Projects/SDL",
	defines     = { "SDL2_BUILDING", "SDL2_STATIC", "HAVE_LIBC", "_WIN32_WINNT=_WIN32_WINNT_WINXP" },
	includedirs = { "Projects/SDL/src/include" },
	-- The DLL drops SDL2_STATIC for DLL_EXPORT, compiles the version .rc, and links the Win32 libraries
	-- the static lib's consumer would otherwise provide (SDL/CMakeLists.txt's EXTRA_LIBS).
	shared = { {
		defines     = { "DLL_EXPORT" },
		dropdefines = { "SDL2_STATIC" },
		addfiles    = { "Projects/SDL/src/src/main/windows/version.rc" },
		extra = function()
			links { "dinput8", "user32", "gdi32", "winmm", "imm32", "ole32", "oleaut32",
				"version", "uuid", "advapi32", "setupapi", "shell32" }
		end,
	} },
	files = {
		-- general (non-recursive globs, as in the CMake build)
		"Projects/SDL/src/src/*.c",
		"Projects/SDL/src/src/atomic/*.c", "Projects/SDL/src/src/audio/*.c",
		"Projects/SDL/src/src/cpuinfo/*.c", "Projects/SDL/src/src/dynapi/*.c",
		"Projects/SDL/src/src/events/*.c", "Projects/SDL/src/src/file/*.c",
		"Projects/SDL/src/src/joystick/*.c", "Projects/SDL/src/src/haptic/*.c",
		"Projects/SDL/src/src/hidapi/*.c", "Projects/SDL/src/src/libm/*.c",
		"Projects/SDL/src/src/locale/*.c", "Projects/SDL/src/src/misc/*.c",
		"Projects/SDL/src/src/power/*.c", "Projects/SDL/src/src/render/*.c",
		"Projects/SDL/src/src/render/*/*.c", "Projects/SDL/src/src/sensor/*.c",
		"Projects/SDL/src/src/stdlib/*.c", "Projects/SDL/src/src/thread/*.c",
		"Projects/SDL/src/src/timer/*.c", "Projects/SDL/src/src/video/*.c",
		"Projects/SDL/src/src/video/yuv2rgb/*.c",
		"Projects/SDL/src/src/audio/dummy/*.c", "Projects/SDL/src/src/audio/disk/*.c",
		"Projects/SDL/src/src/joystick/virtual/*.c",
		"Projects/SDL/src/src/video/dummy/*.c", "Projects/SDL/src/src/video/offscreen/*.c",
		-- Windows backends
		"Projects/SDL/src/src/core/windows/*.c", "Projects/SDL/src/src/misc/windows/*.c",
		"Projects/SDL/src/src/audio/winmm/*.c", "Projects/SDL/src/src/audio/directsound/*.c",
		"Projects/SDL/src/src/audio/wasapi/*.c", "Projects/SDL/src/src/video/windows/*.c",
		"Projects/SDL/src/src/thread/generic/SDL_syscond.c",
		"Projects/SDL/src/src/thread/windows/SDL_syscond_cv.c",
		"Projects/SDL/src/src/thread/windows/SDL_sysmutex.c",
		"Projects/SDL/src/src/thread/windows/SDL_syssem.c",
		"Projects/SDL/src/src/thread/windows/SDL_systhread.c",
		"Projects/SDL/src/src/thread/windows/SDL_systls.c",
		"Projects/SDL/src/src/sensor/windows/*.c",
		"Projects/SDL/src/src/power/windows/SDL_syspower.c",
		"Projects/SDL/src/src/locale/windows/*.c", "Projects/SDL/src/src/filesystem/windows/*.c",
		"Projects/SDL/src/src/timer/windows/*.c", "Projects/SDL/src/src/loadso/windows/*.c",
		"Projects/SDL/src/src/joystick/windows/*.c", "Projects/SDL/src/src/haptic/windows/*.c",
		-- HIDAPI's joystick drivers (CheckHIDAPI); hidapi/windows/hid.c is #included by SDL_hidapi.c.
		"Projects/SDL/src/src/joystick/hidapi/*.c",
	},
})

-- rapidjson is header-only (no library) - its headers are copied in the "headers" project below.

-- --------------------------------------------------------------------------------------------
-- headers: assemble include\ from each library's own headers, the way install_include() did under
-- CMake (consumers add $(jdependencies_home)\include and its mongoose6/lua5.3 subdirs). No library
-- install step is needed - common_project() already wrote the .lib into Lib\. Windows copies it all;
-- elsewhere the core set, and where there is a renderer SDL's (for the engine's input types, even
-- where SDL itself is not built), libressl's, RmlUi's and curl's.
headers_project {
	{ dir = "Projects/zlib/include" },
	{ file = "Projects/bzip2/src/bzlib.h" },
	{ file = "Projects/zstd/src/lib/zstd.h" },
	{ file = "Projects/zstd/src/lib/zdict.h" },
	{ file = "Projects/zstd/src/lib/zstd_errors.h" },
	-- the LZMA SDK's decoder headers in a folder of their own (<lzma/LzmaDec.h>): its names (7zTypes.h) are generic
	{ file = "Projects/lzma/src/C/7zTypes.h", to = "lzma" },
	{ file = "Projects/lzma/src/C/LzmaDec.h", to = "lzma" },
	{ file = "Projects/lzma/src/C/Lzma2Dec.h", to = "lzma" },
	{ dir = "Projects/png/include" },
	{ file = "Projects/jpeg/include/jconfig.h" },
	{ file = "Projects/jpeg/src/src/jpeglib.h" },
	{ file = "Projects/jpeg/src/src/jmorecfg.h" },
	{ file = "Projects/jpeg/src/src/jerror.h" },
	{ dir = "Projects/tinyxml/include" },
	{ dir = "Projects/lua5.3/include" },
	{ dir = "Projects/lua5.4/include" },
	{ dir = "Projects/squirrel/include" },
	{ dir = "Projects/sqstdlib/include" },
	{ file = "Projects/angelscript/src/angelscript/include/angelscript.h" },
	{ file = "Projects/angelscript/src/add_on/autowrapper/aswrappedcall.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/contextmgr/*.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/datetime/*.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/scriptany/*.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/scriptarray/*.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/scriptbuilder/*.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/scriptdictionary/*.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/scriptgrid/*.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/scripthandle/*.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/scripthelper/*.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/scriptmath/*.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/scriptstdstring/*.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/serializer/*.h", to = "angelscript" },
	{ files = "Projects/angelscript/src/add_on/weakref/*.h", to = "angelscript" },
	{ file = "Projects/miniaudio/src/miniaudio.h" },
	-- opus's public headers, where its own CMake installs them (<opus/opus.h>; opus_custom.h is for custom
	-- modes, which are not built)
	{ file = "Projects/opus/src/include/opus.h", to = "opus" },
	{ file = "Projects/opus/src/include/opus_defines.h", to = "opus" },
	{ file = "Projects/opus/src/include/opus_multistream.h", to = "opus" },
	{ file = "Projects/opus/src/include/opus_projection.h", to = "opus" },
	{ file = "Projects/opus/src/include/opus_types.h", to = "opus" },
	-- speexdsp's public headers, where its own install puts them (<speex/speex_echo.h>), with our
	-- speexdsp_config_types.h beside them (speexdsp_types.h includes it from its own folder)
	{ files = "Projects/speexdsp/src/include/speex/*.h", to = "speex" },
	{ file = "Projects/speexdsp/include/speex/speexdsp_config_types.h", to = "speex" },
	{ dir = "Projects/mongoose6/include" },
	{ dir = "Projects/mongoose7/include" },
	{ dir = "Projects/sqlite/include" },
	{ dir = "Projects/enet/src/include" },
	{ files = "Projects/RakNet/src/Source/*.h", to = "RakNet" },
	-- media + font + misc
	{ dir = "Projects/ogg/include", systems = WINDOWS },
	{ dir = "Projects/ogg/src/include", systems = WINDOWS },
	{ dir = "Projects/vorbis/src/include", systems = WINDOWS },
	{ dir = "Projects/theora/src/include", systems = WINDOWS },
	{ dir = "Projects/freetype/include", systems = WINDOWS },
	{ dir = "Projects/glew/include", systems = WINDOWS },
	{ dir = "Projects/pcre2/include", systems = WINDOWS },
	{ files = "Projects/harfbuzz/src/*.h", systems = WINDOWS },
	-- misc
	{ dir = "Projects/MinHook/include", systems = WINDOWS },
	{ files = "Projects/asmjit/src/src/*.h", recursive = true, systems = WINDOWS },
	{ dir = "Projects/discord-rpc/src/include", systems = WINDOWS },
	{ file = "Projects/libzip/src/lib/zip.h", systems = WINDOWS },
	{ file = "Projects/libzip/zipconf.h", systems = WINDOWS },
	{ dir = "Projects/rapidjson/include", systems = WINDOWS },
	{ dir = "Projects/SDL/src/include", systems = GUI },
	{ dir = "Projects/libressl/src/include", systems = TLS },
	-- graphics / network / UI
	{ dir = "Projects/curl/src/include", systems = TLS },
	{ dir = "Projects/pixman/include", systems = WINDOWS },
	{ dir = "Projects/cairo/include", systems = WINDOWS },
	{ dir = "Projects/litehtml/src/include", systems = WINDOWS },
	-- gumbo's public headers only (its src holds the internal ones), where its own CMake installs them
	{ file = "Projects/litehtml/src/src/gumbo/src/gumbo.h", to = "gumbo", systems = WINDOWS },
	{ file = "Projects/litehtml/src/src/gumbo/src/tag_enum.h", to = "gumbo", systems = WINDOWS },
	{ dir = "Projects/RmlUi/Include", systems = GUI },
	-- lunasvg.h, for the host to set the SVG image loader (lunasvg::setImageLoader); plutovg's stays private
	{ file = "Projects/lunasvg/src/include/lunasvg.h", systems = GUI },
	-- ThorVG's public headers, together (thorvg_lottie.h includes "thorvg.h"): <thorvg/thorvg.h>, <thorvg/thorvg_lottie.h>
	{ file = "Projects/thorvg/src/inc/thorvg.h", to = "thorvg", systems = GUI },
	{ file = "Projects/thorvg/src/src/modules/lottie/thorvg_lottie.h", to = "thorvg", systems = GUI },
	{ file = "Projects/thorvg/mesh/thorvg_mesh.h", to = "thorvg", systems = GUI },
	-- libtess2's header, under libtess2/ as its own Bazel build makes it available (<libtess2/tesselator.h>)
	{ file = "Projects/libtess2/src/Include/tesselator.h", to = "libtess2", systems = GUI },
	{ dir = "Projects/flac/src/include/FLAC", to = "FLAC" },
	{ dir = "Projects/flac/src/include/FLAC++", to = "FLAC++" },
	-- bsdiff + prebuilt bass header
	{ dir = "Projects/bsdiff/src/include", systems = WINDOWS },
	{ file = "Projects/bass/src/c/bass.h", systems = WINDOWS },
}
-- --------------------------------------------------------------------------------------------
-- The remaining Win32 / heavier libraries follow below (SDL, libressl, curl, cairo, pixman,
-- litehtml + gumbo, RmlUi, flac, bsdiff + libdivsufsort, and the prebuilt bass).

-- --------------------------------------------------------------------------------------------
-- libressl: crypto + ssl (no tls lib), 4.4.0. The source lists are src/crypto/CMakeLists.txt's and
-- src/ssl/CMakeLists.txt's; after an update, take them again from there. OPENSSL_NO_ASM everywhere, so no
-- assembly and no CPU detection: the generic crypto/arch/arm headers serve every architecture, which
-- also lets the Apple build compile all of its architectures in one go. The shared builds export through
-- a generated .def (libressl_def below); static libs need none of that.
--
-- Windows: _WIN32_WINNT is Vista's, as LibreSSL asks. Three things it uses are Vista's
-- (InitOnceExecuteOnce, BCryptGenRandom, inet_pton), and on XP builds YY-Thunks supplies all three: its
-- object defines their __imp_ symbols, so nothing imports them from the system. A target built without
-- YY-Thunks (ARM64) has them natively and links bcrypt.
local libressl_defines = WINDOWS_TARGET and {
	"LIBRESSL_INTERNAL", "OPENSSL_NO_HW_PADLOCK", "__BEGIN_HIDDEN_DECLS=", "__END_HIDDEN_DECLS=",
	"_CRT_SECURE_NO_WARNINGS", "_CRT_DEPRECATED_NO_WARNINGS", "_REENTRANT", "_POSIX_THREAD_SAFE_FUNCTIONS",
	"WIN32_LEAN_AND_MEAN", "_WIN32_WINNT=0x0600", "NO_SYSLOG", "inline=__inline", "HAVE_LITTLE_ENDIAN",
	"HAVE_STRNLEN", "OPENSSL_NO_ASM", "SIZEOF_TIME_T=8",
} or LINUX_TARGET and {
	-- glibc, as LibreSSL's own CMake finds it (2.39), less arc4random_buf/strlcpy/strlcat: glibc has those only
	-- from 2.36/2.38, and LibreSSL's compat copies keep a program running on an older one.
	"LIBRESSL_INTERNAL", "OPENSSL_NO_HW_PADLOCK", "__BEGIN_HIDDEN_DECLS=", "__END_HIDDEN_DECLS=",
	"OPENSSL_NO_ASM", "SIZEOF_TIME_T=8", "_DEFAULT_SOURCE", "_BSD_SOURCE", "_GNU_SOURCE", "_POSIX_SOURCE",
	"HAVE_ARPA_NAMESER_H", "HAVE_ASPRINTF", "HAVE_CLOCK_GETTIME", "HAVE_ENDIAN_H", "HAVE_ERR_H",
	"HAVE_EXPLICIT_BZERO", "HAVE_FTRUNCATE", "HAVE_GETAUXVAL", "HAVE_GETDELIM", "HAVE_GETENTROPY",
	"HAVE_GETLINE", "HAVE_GETOPT", "HAVE_GETPAGESIZE", "HAVE_MEMMEM", "HAVE_NETINET_IP_H", "HAVE_REALLOCARRAY",
	"HAVE_RESOLV_H", "HAVE_STRCASECMP", "HAVE_STRNDUP", "HAVE_STRNLEN", "HAVE_STRSEP", "HAVE_SYSLOG",
	"HAVE_VSYSLOG",
} or BSD_TARGET and {
	-- FreeBSD 14's libc, as LibreSSL's own CMake finds it (cross-configured against a 14.3 sysroot).
	"LIBRESSL_INTERNAL", "OPENSSL_NO_HW_PADLOCK", "__BEGIN_HIDDEN_DECLS=", "__END_HIDDEN_DECLS=",
	"OPENSSL_NO_ASM", "SIZEOF_TIME_T=8",
	"HAVE_ARC4RANDOM_BUF", "HAVE_ARC4RANDOM_UNIFORM", "HAVE_ARPA_NAMESER_H", "HAVE_ASPRINTF", "HAVE_CLOCK_GETTIME",
	"HAVE_ENDIAN_H", "HAVE_ERR_H", "HAVE_EXPLICIT_BZERO", "HAVE_FTRUNCATE", "HAVE_GETDELIM", "HAVE_GETENTROPY",
	"HAVE_GETLINE", "HAVE_GETOPT", "HAVE_GETPAGESIZE", "HAVE_GETPROGNAME", "HAVE_MACHINE_ENDIAN_H", "HAVE_MEMMEM",
	"HAVE_NETINET_IP_H", "HAVE_REALLOCARRAY", "HAVE_RESOLV_H", "HAVE_STRCASECMP", "HAVE_STRLCAT", "HAVE_STRLCPY",
	"HAVE_STRNDUP", "HAVE_STRNLEN", "HAVE_STRSEP", "HAVE_STRTONUM", "HAVE_SYSLOG", "HAVE_TIMESPECSUB",
	"HAVE_TIMINGSAFE_BCMP", "HAVE_TIMINGSAFE_MEMCMP", "HAVE_VSYSLOG",
} or {
	-- The libc of macOS, iOS and Android has these, so the compat headers use the system's.
	"LIBRESSL_INTERNAL", "OPENSSL_NO_HW_PADLOCK", "__BEGIN_HIDDEN_DECLS=", "__END_HIDDEN_DECLS=",
	"OPENSSL_NO_ASM", "SIZEOF_TIME_T=8",
	"HAVE_ASPRINTF", "HAVE_GETDELIM", "HAVE_GETLINE", "HAVE_GETOPT", "HAVE_GETPAGESIZE",
	"HAVE_GETPROGNAME", "HAVE_STRCASECMP", "HAVE_STRLCAT", "HAVE_STRLCPY", "HAVE_STRNDUP", "HAVE_STRNLEN",
	"HAVE_STRSEP", "HAVE_TIMEGM", "HAVE_ARC4RANDOM_BUF", "HAVE_GETENTROPY", "HAVE_TIMINGSAFE_BCMP",
	"HAVE_CLOCK_GETTIME", "HAVE_D_NAMLEN", "HAVE_D_TYPE", "HAVE_ERR_H", "HAVE_MEMMEM", "HAVE_POLL",
	"HAVE_READPASSPHRASE_H", "HAVE_STRTONUM",
}

-- crypto's lock, BIO and UI sources for the platform.
local LIBRESSL_PLATFORM_CRYPTO = srcs("Projects/libressl/src/crypto", WINDOWS_TARGET and
	{ "compat/crypto_lock_win", "bio/b_win", "ui/ui_openssl_win" } or
	{ "crypto_lock", "bio/b_posix", "ui/ui_openssl" })

-- What the C library lacks, from src/crypto (CMake's COMPAT_SRC, as its checks come out for the defines
-- above). Both libraries' DLLs build these in.
local LIBRESSL_PLATFORM = srcs("Projects/libressl/src/crypto", WINDOWS_TARGET and {
	"compat/posix_win", "compat/bsd-asprintf", "compat/getdelim", "compat/getline", "compat/getopt_long",
	"compat/getpagesize", "compat/getprogname_windows", "compat/strcasecmp", "compat/strlcat",
	"compat/strlcpy", "compat/strndup", "compat/strsep", "compat/strtonum", "compat/explicit_bzero_win",
	"compat/arc4random", "compat/arc4random_uniform", "compat/getentropy_win", "compat/timingsafe_bcmp",
} or LINUX_TARGET and {
	-- What LibreSSL's CMake compiles on glibc, and the three left out of the defines above.
	"compat/getprogname_linux", "compat/strtonum", "compat/timingsafe_bcmp", "compat/strlcat", "compat/strlcpy",
	"compat/arc4random", "compat/arc4random_uniform",
} or BSD_TARGET and {} or { "compat/explicit_bzero" })
-- FreeBSD's libc has reallocarray and timingsafe_memcmp too: CMake compiles only the first three there.
local LIBRESSL_COMPAT = table.join(LIBRESSL_PLATFORM, srcs("Projects/libressl/src/crypto", table.join({
	"compat/freezero", "compat/recallocarray", "compat/syslog_r",
}, BSD_TARGET and {} or { "compat/timingsafe_memcmp" }, (LINUX_TARGET or BSD_TARGET) and {} or { "compat/reallocarray" })))

-- Each library's hidden/ (its own copies of the public headers, marking what is internal) comes before
-- include/, as in the CMake build.
local LIBRESSL_ARCH = { "Projects/libressl/src/crypto/arch/arm", "Projects/libressl/src/crypto/bn/arch/arm" }
local LIBRESSL_CRYPTO_DIRS = {}
for _, d in ipairs({ "aes", "asn1", "bio", "bn", "bytestring", "conf", "dh", "dsa", "curve25519", "ec",
		"ecdh", "ecdsa", "err", "evp", "hidden", "hmac", "lhash", "mlkem", "modes", "ocsp", "pkcs12", "rsa",
		"sha", "stack", "x509" }) do
	LIBRESSL_CRYPTO_DIRS[#LIBRESSL_CRYPTO_DIRS + 1] = "Projects/libressl/src/crypto/" .. d
end
local libressl_crypto_includes = table.join({ "Projects/libressl/src/crypto" }, LIBRESSL_CRYPTO_DIRS,
	{ "Projects/libressl/src/include/compat", "Projects/libressl/src/include" }, LIBRESSL_ARCH)
local libressl_ssl_includes = table.join({
	"Projects/libressl/src/ssl", "Projects/libressl/src/ssl/hidden", "Projects/libressl/src/crypto",
	"Projects/libressl/src/crypto/bio", "Projects/libressl/src/include/compat",
	"Projects/libressl/src/include" }, LIBRESSL_ARCH)

-- Mirrors the CMake export_symbol macro on Windows: build a module-definition (.def) from a libressl
-- .sym (newline-separated symbol names) as "EXPORTS\n" + the names, and feed it to /DEF. removeSyms
-- drops entries (crypto's CRYPTO_UNEXPORT).
-- The .def is written under .jbuild/gen (gitignored) each generate; returns an absolute path for /DEF.
local function libressl_def(name, symRelPath, removeSyms)
	local syms = {}
	for line in io.lines(path.getabsolute(symRelPath)) do
		local s = line:gsub("%s+$", "")
		if s ~= "" then
			local drop = false
			if removeSyms then
				for _, r in ipairs(removeSyms) do if s == r then drop = true break end end
			end
			if not drop then syms[#syms + 1] = s end
		end
	end
	os.mkdir(path.getabsolute(".jbuild/gen"))
	local defPath = path.getabsolute(".jbuild/gen/" .. name .. ".def")
	local f = io.open(defPath, "w")
	f:write("EXPORTS\n")
	for _, s in ipairs(syms) do f:write(s .. "\n") end
	f:close()
	return defPath
end

-- crypto: src/crypto/CMakeLists.txt's CRYPTO_SRC (408 files).
local LIBRESSL_CRYPTO = srcs("Projects/libressl/src/crypto", {
	"crypto_err", "crypto_ex_data", "crypto_init", "crypto_legacy", "crypto_memory", "aes/aes", "aes/aes_core",
	"asn1/a_bitstr", "asn1/a_enum", "asn1/a_int", "asn1/a_mbstr", "asn1/a_object", "asn1/a_octet",
	"asn1/a_pkey", "asn1/a_print", "asn1/a_pubkey", "asn1/a_strex", "asn1/a_string", "asn1/a_strnid",
	"asn1/a_time", "asn1/a_time_posix", "asn1/a_time_tm", "asn1/a_type", "asn1/a_utf8", "asn1/asn1_err",
	"asn1/asn1_gen", "asn1/asn1_item", "asn1/asn1_lib", "asn1/asn1_old", "asn1/asn1_old_lib", "asn1/asn1_par",
	"asn1/asn1_types", "asn1/asn_mime", "asn1/asn_moid", "asn1/bio_asn1", "asn1/bio_ndef", "asn1/p5_pbe",
	"asn1/p5_pbev2", "asn1/p8_pkey", "asn1/t_crl", "asn1/t_req", "asn1/t_spki", "asn1/t_x509", "asn1/t_x509a",
	"asn1/tasn_dec", "asn1/tasn_enc", "asn1/tasn_fre", "asn1/tasn_new", "asn1/tasn_prn", "asn1/tasn_typ",
	"asn1/tasn_utl", "asn1/x_algor", "asn1/x_attrib", "asn1/x_bignum", "asn1/x_crl", "asn1/x_exten",
	"asn1/x_long", "asn1/x_name", "asn1/x_pubkey", "asn1/x_req", "asn1/x_sig", "asn1/x_spki", "asn1/x_val",
	"asn1/x_x509", "asn1/x_x509a", "bf/blowfish", "bio/b_dump", "bio/b_print", "bio/b_sock", "bio/bf_buff",
	"bio/bf_nbio", "bio/bf_null", "bio/bio_cb", "bio/bio_err", "bio/bio_lib", "bio/bio_meth", "bio/bss_acpt",
	"bio/bss_bio", "bio/bss_conn", "bio/bss_dgram", "bio/bss_fd", "bio/bss_file", "bio/bss_mem", "bio/bss_null",
	"bio/bss_sock", "bn/bn_add", "bn/bn_add_sub", "bn/bn_bpsw", "bn/bn_const", "bn/bn_convert", "bn/bn_ctx",
	"bn/bn_div", "bn/bn_err", "bn/bn_exp", "bn/bn_gcd", "bn/bn_isqrt", "bn/bn_kron", "bn/bn_lib", "bn/bn_mod",
	"bn/bn_mod_sqrt", "bn/bn_mod_words", "bn/bn_mont", "bn/bn_mul", "bn/bn_prime", "bn/bn_primitives",
	"bn/bn_print", "bn/bn_rand", "bn/bn_recp", "bn/bn_shift", "bn/bn_small_primes", "bn/bn_sqr", "bn/bn_word",
	"buffer/buf_err", "buffer/buffer", "bytestring/bs_ber", "bytestring/bs_cbb", "bytestring/bs_cbs",
	"camellia/camellia", "cast/cast", "chacha/chacha", "cmac/cm_ameth", "cmac/cm_pmeth", "cmac/cmac",
	"cms/cms_asn1", "cms/cms_att", "cms/cms_dd", "cms/cms_enc", "cms/cms_env", "cms/cms_err", "cms/cms_ess",
	"cms/cms_io", "cms/cms_kari", "cms/cms_lib", "cms/cms_pwri", "cms/cms_sd", "cms/cms_smime", "conf/conf_api",
	"conf/conf_def", "conf/conf_err", "conf/conf_lib", "conf/conf_mod", "conf/conf_sap", "ct/ct_b64",
	"ct/ct_err", "ct/ct_log", "ct/ct_oct", "ct/ct_policy", "ct/ct_prn", "ct/ct_sct", "ct/ct_sct_ctx",
	"ct/ct_vfy", "ct/ct_x509v3", "curve25519/curve25519-generic", "curve25519/curve25519", "des/des",
	"des/des_cksum", "des/des_enc", "des/des_fcrypt", "des/des_key", "dh/dh_ameth", "dh/dh_asn1", "dh/dh_check",
	"dh/dh_err", "dh/dh_gen", "dh/dh_key", "dh/dh_lib", "dh/dh_pmeth", "dsa/dsa_ameth", "dsa/dsa_asn1",
	"dsa/dsa_err", "dsa/dsa_gen", "dsa/dsa_key", "dsa/dsa_lib", "dsa/dsa_meth", "dsa/dsa_ossl", "dsa/dsa_pmeth",
	"dsa/dsa_prn", "ec/ec_ameth", "ec/ec_asn1", "ec/ec_convert", "ec/ec_curve", "ec/ec_err", "ec/ec_field",
	"ec/ec_key", "ec/ec_lib", "ec/ec_mult", "ec/ec_pmeth", "ec/eck_prn", "ec/ecp_hp_methods", "ec/ecp_methods",
	"ec/ecx_methods", "ecdh/ecdh", "ecdsa/ecdsa", "engine/engine_stubs", "err/err", "err/err_all",
	"err/err_prn", "evp/bio_b64", "evp/bio_enc", "evp/bio_md", "evp/e_aes", "evp/e_bf", "evp/e_camellia",
	"evp/e_cast", "evp/e_chacha", "evp/e_chacha20poly1305", "evp/e_des", "evp/e_des3", "evp/e_idea",
	"evp/e_null", "evp/e_rc2", "evp/e_rc4", "evp/e_sm4", "evp/e_xcbc_d", "evp/evp_aead", "evp/evp_cipher",
	"evp/evp_digest", "evp/evp_encode", "evp/evp_err", "evp/evp_key", "evp/evp_names", "evp/evp_pbe",
	"evp/evp_pkey", "evp/m_md4", "evp/m_md5", "evp/m_md5_sha1", "evp/m_null", "evp/m_ripemd", "evp/m_sha1",
	"evp/m_sha3", "evp/m_sigver", "evp/m_sm3", "evp/p_legacy", "evp/p_lib", "evp/p_sign", "evp/p_verify",
	"evp/pmeth_fn", "evp/pmeth_gn", "evp/pmeth_lib", "hkdf/hkdf", "hmac/hm_ameth", "hmac/hm_pmeth", "hmac/hmac",
	"idea/idea", "kdf/hkdf_evp", "kdf/kdf_err", "kdf/tls1_prf", "lhash/lhash", "md4/md4", "md5/md5",
	"mlkem/mlkem", "mlkem/mlkem_internal", "mlkem/mlkem_key", "modes/cbc128", "modes/ccm128", "modes/cfb128",
	"modes/ctr128", "modes/gcm128", "modes/ofb128", "modes/xts128", "objects/obj_dat", "objects/obj_err",
	"objects/obj_lib", "objects/obj_xref", "ocsp/ocsp_asn", "ocsp/ocsp_cl", "ocsp/ocsp_err", "ocsp/ocsp_ext",
	"ocsp/ocsp_ht", "ocsp/ocsp_lib", "ocsp/ocsp_prn", "ocsp/ocsp_srv", "ocsp/ocsp_vfy", "pem/pem_all",
	"pem/pem_err", "pem/pem_info", "pem/pem_lib", "pem/pem_oth", "pem/pem_pk8", "pem/pem_pkey", "pem/pem_sign",
	"pem/pem_x509", "pem/pem_xaux", "pem/pvkfmt", "pkcs12/p12_add", "pkcs12/p12_asn", "pkcs12/p12_attr",
	"pkcs12/p12_crt", "pkcs12/p12_decr", "pkcs12/p12_init", "pkcs12/p12_key", "pkcs12/p12_kiss",
	"pkcs12/p12_mutl", "pkcs12/p12_npas", "pkcs12/p12_p8d", "pkcs12/p12_p8e", "pkcs12/p12_sbag",
	"pkcs12/p12_utl", "pkcs12/pk12err", "pkcs7/pk7_asn1", "pkcs7/pk7_attr", "pkcs7/pk7_doit", "pkcs7/pk7_lib",
	"pkcs7/pk7_mime", "pkcs7/pk7_smime", "pkcs7/pkcs7err", "poly1305/poly1305", "rand/rand_err",
	"rand/rand_lib", "rand/randfile", "rc2/rc2", "rc4/rc4", "ripemd/ripemd", "rsa/rsa_ameth", "rsa/rsa_asn1",
	"rsa/rsa_blinding", "rsa/rsa_chk", "rsa/rsa_eay", "rsa/rsa_err", "rsa/rsa_gen", "rsa/rsa_lib",
	"rsa/rsa_meth", "rsa/rsa_none", "rsa/rsa_oaep", "rsa/rsa_pk1", "rsa/rsa_pmeth", "rsa/rsa_prn",
	"rsa/rsa_pss", "rsa/rsa_saos", "rsa/rsa_sign", "rsa/rsa_x931", "sha/sha1", "sha/sha256", "sha/sha3",
	"sha/sha512", "sm3/sm3", "sm4/sm4", "stack/stack", "ts/ts_asn1", "ts/ts_conf", "ts/ts_err", "ts/ts_lib",
	"ts/ts_req_print", "ts/ts_req_utils", "ts/ts_rsp_print", "ts/ts_rsp_sign", "ts/ts_rsp_utils",
	"ts/ts_rsp_verify", "ts/ts_verify_ctx", "txt_db/txt_db", "ui/ui_err", "ui/ui_lib", "ui/ui_null",
	"x509/by_dir", "x509/by_file", "x509/by_mem", "x509/x509_addr", "x509/x509_akey", "x509/x509_akeya",
	"x509/x509_alt", "x509/x509_asid", "x509/x509_att", "x509/x509_bcons", "x509/x509_bitst", "x509/x509_cmp",
	"x509/x509_conf", "x509/x509_constraints", "x509/x509_cpols", "x509/x509_crld", "x509/x509_d2",
	"x509/x509_def", "x509/x509_err", "x509/x509_ext", "x509/x509_extku", "x509/x509_genn", "x509/x509_ia5",
	"x509/x509_info", "x509/x509_int", "x509/x509_issuer_cache", "x509/x509_lib", "x509/x509_lu",
	"x509/x509_ncons", "x509/x509_obj", "x509/x509_ocsp", "x509/x509_pcons", "x509/x509_pku", "x509/x509_pmaps",
	"x509/x509_policy", "x509/x509_prn", "x509/x509_purp", "x509/x509_r2x", "x509/x509_req", "x509/x509_set",
	"x509/x509_siginfo", "x509/x509_skey", "x509/x509_trs", "x509/x509_txt", "x509/x509_utl", "x509/x509_v3",
	"x509/x509_verify", "x509/x509_vfy", "x509/x509_vpm", "x509/x509cset", "x509/x509name", "x509/x509rset",
	"x509/x509spki", "x509/x509type", "x509/x_all",
})

-- ssl: src/ssl/CMakeLists.txt's SSL_SRC (53 files), and BS_SRC, the bytestring copies only the DLL
-- builds.
local LIBRESSL_SSL = srcs("Projects/libressl/src/ssl", {
	"bio_ssl", "d1_both", "d1_lib", "d1_pkt", "d1_srtp", "dtls12_handshake_msg", "pqueue", "s3_cbc", "s3_lib",
	"ssl_asn1", "ssl_both", "ssl_cert", "ssl_ciph", "ssl_ciphers", "ssl_clnt", "ssl_err", "ssl_init", "ssl_kex",
	"ssl_lib", "ssl_methods", "ssl_pkt", "ssl_rsa", "ssl_seclevel", "ssl_sess", "ssl_sigalgs", "ssl_srvr",
	"ssl_stat", "ssl_tlsext", "ssl_transcript", "ssl_txt", "ssl_versions", "t1_enc", "t1_lib", "tls_buffer",
	"tls_content", "tls_key_share", "tls_lib", "tls12_key_schedule", "tls12_legacy", "tls12_lib",
	"tls12_record", "tls12_record_layer", "tls13_client", "tls13_error", "tls13_handshake",
	"tls13_handshake_msg", "tls13_key_schedule", "tls13_legacy", "tls13_lib", "tls13_quic", "tls13_record",
	"tls13_record_layer", "tls13_server",
})
local LIBRESSL_SSL_BYTESTRING = srcs("Projects/libressl/src/ssl", {
	"bs_ber", "bs_cbb", "bs_cbs",
})

dep("crypto", {
	systems     = TLS,
	defines     = table.join(libressl_defines, { "LIBRESSL_CRYPTO_INTERNAL" }),
	includedirs = libressl_crypto_includes,
	-- DLL is crypto-57 (major version from src/crypto/VERSION), import library crypto.lib. Exports via
	-- the generated .def; links the Win32 libs the CMake build names (ws2_32 is workspace-scope).
	shared = { { extra = function()
		targetname "crypto-57"
		implibname "crypto"
		links { "bcrypt", "shell32", "comdlg32" }
		linkoptions { '/DEF:"' .. libressl_def("crypto",
			"Projects/libressl/src/crypto/crypto.sym", { "BIO_s_log" }) .. '"' }
	end } },
	files = table.join(LIBRESSL_CRYPTO, LIBRESSL_PLATFORM_CRYPTO, LIBRESSL_COMPAT),
})

dep("ssl", {
	systems     = TLS,
	defines     = libressl_defines,
	includedirs = libressl_ssl_includes,
	-- DLL is ssl-60 (src/ssl/VERSION), import library ssl.lib; exports via the generated .def and links
	-- the crypto DLL (ssl is layered on it) plus the CMake's Win32 libs. The crypto DLL exports neither
	-- the bytestring functions nor the C library stand-ins, so the ssl DLL builds its own, as CMake's does;
	-- the static library leaves them to crypto's (two copies would clash where both are linked).
	shared = { {
		addfiles = table.join(LIBRESSL_SSL_BYTESTRING, LIBRESSL_COMPAT),
		extra    = function()
			targetname "ssl-60"
			implibname "ssl"
			links { "crypto", "bcrypt", "shell32", "comdlg32" }
			linkoptions { '/DEF:"' .. libressl_def("ssl", "Projects/libressl/src/ssl/ssl.sym") .. '"' }
		end,
	} },
	files       = LIBRESSL_SSL,
})

-- --------------------------------------------------------------------------------------------
-- Remaining from-source libraries: graphics / network / UI. Windows needs no generated headers.

-- Built everywhere but Android, on LibreSSL as here, so a program links it statically and needs no libcurl
-- or libssl where it runs (macOS too, though it has a libcurl of its own). curl takes its platform from a
-- configure-made curl_config.h: Projects/curl/apple's (also iOS's), linux's and freebsd's were made by curl's
-- own CMake (freebsd's cross-configured against a FreeBSD 14.3 sysroot), with nothing in them about TLS or
-- zlib - those are the defines.
--
-- Windows takes one too (curl's config-win32.h is for Visual Studio 2010-2013 only since 8.13):
-- Projects/curl/windows's was made by curl's own CMake against this LibreSSL and zlib, with the features
-- below, and holds every Windows setting; regenerate it after updating curl. It is built for Vista (since
-- 8.19.0 curl refuses anything older); what it calls from Vista on - BCryptGenRandom, if_nametoindex and
-- the rest - YY-Thunks supplies on XP builds, as for LibreSSL.
dep("curl", {
	systems = { "windows", "macosx", "ios", "linux", "bsd" },
	defines = not WINDOWS_TARGET and {
		"HAVE_CONFIG_H", "BUILDING_LIBCURL", "CURL_STATICLIB", "USE_OPENSSL", "HAVE_LIBZ", "HAVE_ZLIB_H",
		"HAVE_ZSTD", "CURL_DISABLE_OPENSSL_AUTO_LOAD_CONFIG",
	} or {
		"HAVE_CONFIG_H", "BUILDING_LIBCURL", "CURL_STATICLIB", "_WIN32_WINNT=0x0600",
	},
	includedirs = table.join({ WINDOWS_TARGET and "Projects/curl/windows" or LINUX_TARGET and "Projects/curl/linux"
		or BSD_TARGET and "Projects/curl/freebsd" or "Projects/curl/apple" },
		{ "Projects/curl/src/include", "Projects/curl/src/lib",
		"Projects/libressl/src/include", "Projects/zlib/include", "Projects/zstd/src/lib" }),
	-- The DLL drops CURL_STATICLIB, compiles the version .rc, and links the ssl/crypto/zlib/zstd DLLs and bcrypt
	-- (wldap32/ws2_32/crypt32/iphlpapi are already workspace-scope).
	shared = { {
		dropdefines = { "CURL_STATICLIB" },
		addfiles    = { "Projects/curl/src/lib/**.rc" },
		extra       = function() links { "ssl", "crypto", "zlib", "zstd", "bcrypt" } end,
	} },
	files = WINDOWS_TARGET and { "Projects/curl/src/lib/**.c" } or {
		"Projects/curl/src/lib/*.c", "Projects/curl/src/lib/curlx/*.c", "Projects/curl/src/lib/vauth/*.c",
		"Projects/curl/src/lib/vdns/*.c", "Projects/curl/src/lib/vquic/*.c", "Projects/curl/src/lib/vssh/*.c",
		"Projects/curl/src/lib/vtls/*.c" },
})

-- meson_files(file, var): the .c/.cpp files named in a meson.build's `var = files(...)` or `var = [...]`;
-- meson_dict_files(file, var, key): those of one key's list in a `var = { 'key': [...], ... }`. pixman and cairo
-- take their source lists from their own meson.build this way.
local function meson_text(file)
	local text = io.readfile(path.join(_SCRIPT_DIR, file))
	if not text then error("no " .. file) end
	return "\n" .. text:gsub("\r", "")  -- so a name on the first line has a newline before it too
end
local function meson_names(block, prefix)
	local t = {}
	for f in block:gmatch("'([^']+%.cp?p?)'") do t[#t + 1] = prefix .. f end
	return t
end
local function meson_files(file, var, prefix)
	local text = meson_text(file)
	local block = text:match("\n" .. var .. "%s*=%s*files%((.-)%)") or text:match("\n" .. var .. "%s*=%s*%[(.-)%]")
	if not block then error("no " .. var .. " in " .. file) end
	return meson_names(block, prefix)
end
local function meson_dict_files(file, var, key, prefix)
	local dict = meson_text(file):match("\n" .. var .. "%s*=%s*{(.-)\n}")
	if not dict then error("no " .. var .. " in " .. file) end
	local block = dict:match("'" .. key:gsub("%-", "%%-") .. "'%s*:%s*%[(.-)%]")
	if not block then error("no " .. key .. " in " .. var .. " in " .. file) end
	return meson_names(block, prefix)
end

-- pixman: plain C (no MMX/SSE2/SSSE3 code, as before) and static only. The sources are pixman/meson.build's
-- pixman_files; pixman-config.h (beside src) and include/pixman-version.h were made by the release's own meson
-- (Dependencies' CLAUDE.md says how), include/pixman.h is a copy of src/pixman/pixman.h. PIXMAN_NO_TLS: meson's
-- TLS is __declspec(thread), which a LoadLibrary'd module can't have on XP; without it the fast-path cache is one
-- static for every thread, as it always was here.
dep("pixman", {
	systems = WINDOWS,
	includedirs = { "Projects/pixman", "Projects/pixman/include", "Projects/pixman/src/pixman" },
	defines = { "HAVE_CONFIG_H", "PIXMAN_NO_TLS" },
	buildoptions = { "/utf-8" },
	files = meson_files("Projects/pixman/src/pixman/meson.build", "pixman_files", "Projects/pixman/src/pixman/"),
})

-- cairo: the win32 surface and fonts, FreeType fonts, PNG, PS, PDF, SVG and script - no DirectWrite (Windows 7's),
-- tee, fontconfig or GObject. The sources are src/meson.build's cairo_sources and its cairo_feature_sources for those
-- features; config.h (beside src, Win32 and x64 merged) and include/cairo-features.h were made by the release's own
-- meson against these libraries (Dependencies' CLAUDE.md says how), include's other headers are copies of src/src's.
-- The defines and flags are meson's: it builds for Vista (SRW locks, InitOnce), which YY-Thunks gives XP.
local CAIRO_MESON = "Projects/cairo/src/src/meson.build"
local CAIRO_SOURCES = (function()
	local t = meson_files(CAIRO_MESON, "cairo_sources", "Projects/cairo/src/src/")
	for _, feature in ipairs({ "cairo-png", "cairo-ft", "cairo-win32", "cairo-win32-font", "cairo-script", "cairo-ps",
		"cairo-pdf", "cairo-svg" }) do
		for _, f in ipairs(meson_dict_files(CAIRO_MESON, "cairo_feature_sources", feature, "Projects/cairo/src/src/")) do
			t[#t + 1] = f
		end
	end
	return t
end)()
dep("cairo", {
	systems = WINDOWS,
	defines = { "CAIRO_COMPILATION", "CAIRO_WIN32_STATIC_BUILD", "WIN32_LEAN_AND_MEAN", "NOMINMAX", "_GNU_SOURCE",
		"_USE_MATH_DEFINES", "_CRT_SECURE_NO_WARNINGS", "_CRT_NONSTDC_NO_WARNINGS",
		"WINVER=_WIN32_WINNT_VISTA", "_WIN32_WINNT=_WIN32_WINNT_VISTA" },
	includedirs = { "Projects/cairo", "Projects/cairo/include", "Projects/cairo/src/src", "Projects/pixman/include",
		"Projects/freetype/include", "Projects/png/include", "Projects/zlib/include" },
	buildoptions = { "/std:c11", "/utf-8", "/wd4146", "/wd4244", "/wd4305", "/wd5286", "/we4013" },
	-- The DLL drops the static-build toggle; cairo's headers then export. It links msimg32, the
	-- zlib/png/freetype DLLs and the pixman static lib (pixman has no shared build).
	shared = { { dropdefines = { "CAIRO_WIN32_STATIC_BUILD" },
		extra = function() links { "msimg32", "zlib", "png", "freetype", "pixman_static" } end } },
	files = CAIRO_SOURCES,
})

dep("litehtml", {
	systems = WINDOWS,
	projname = "litehtml", lang = "C++",
	includedirs = { "Projects/litehtml/src/include",
		"Projects/litehtml/src/include/litehtml",
		"Projects/litehtml/src/src/gumbo/src",
		"Projects/litehtml/src/src/gumbo/visualc/include" },
	files = { "Projects/litehtml/src/src/*.cpp" },
})

dep("gumbo", {
	systems = WINDOWS,
	projname = "gumbo",
	includedirs = { "Projects/litehtml/src/src/gumbo/src",
		"Projects/litehtml/src/src/gumbo/visualc/include" },
	files = { "Projects/litehtml/src/src/gumbo/src/*.c" },
})

-- plutovg and lunasvg: RmlUi's SVG plugin (<svg> and the svg decorator). plutovg is the copy lunasvg's release
-- carries (its CMake's add_subdirectory).
dep("plutovg", {
	systems = GUI,
	defines = { "PLUTOVG_BUILD_STATIC" },
	includedirs = { "Projects/lunasvg/src/plutovg/include" },
	files = { "Projects/lunasvg/src/plutovg/source/*.c" },
})

-- libtess2: tessellates paths (any fill rule, holes, self-intersections) into triangles, for drawing SVG as
-- geometry rather than pixels. src is the master commit in VERSION, unchanged, for the fuzzing fixes after 1.0.2
-- (NaN and range checks, crashes); only Source is built (Contrib holds a nanosvg, Example and Tests are its own).
dep("libtess2", {
	systems = GUI,
	includedirs = { "Projects/libtess2/src/Include" },
	files = { "Projects/libtess2/src/Source/*.c" },
})

-- ThorVG: SVG and Lottie (vector animations), drawn by its CPU engine for now. src is the release tarball unchanged;
-- config/config.h is ours (meson writes it): the CPU engine, SVG, Lottie and TrueType loaders; no file IO, threads,
-- SIMD, OpenMP, Lottie expressions (JerryScript) or PNG/JPG decoders of its own. The files are its meson.build lists.
-- mesh/ is ours, not ThorVG's: an engine drawing into triangle lists (thorvg_mesh.h), on libtess2 and the GPU
-- engines' shared helpers (tvgGpuCommon.cpp), so a program linking thorvg_static links libtess2_static too.
local THORVG = "Projects/thorvg/src/src/"
dep("thorvg", {
	systems = GUI,
	lang = "C++",
	defines = table.join({ "TVG_STATIC" }, WINDOWS_TARGET and { "NOMINMAX" } or {}),
	-- Common.lua's _MSVC_STL_USE_ABORT_AS_DOOM_FUNCTION has the STL call ::abort, and tvgLoaderMgr.cpp includes
	-- <atomic> before anything brings in <cstdlib>
	forceincludes = WINDOWS_TARGET and { "cstdlib" } or nil,
	includedirs = { "Projects/thorvg/config", "Projects/thorvg/src/inc", THORVG .. "common", THORVG .. "renderer",
		THORVG .. "renderer/cpu_engine", THORVG .. "renderer/gpu_engine", THORVG .. "modules", THORVG .. "modules/raw",
		THORVG .. "modules/svg", THORVG .. "modules/lottie", THORVG .. "modules/sfnt", "Projects/thorvg/mesh",
		"Projects/libtess2/src/Include" },
	files = {
		THORVG .. "common/*.cpp", THORVG .. "renderer/*.cpp", THORVG .. "renderer/cpu_engine/*.cpp",
		THORVG .. "renderer/gpu_engine/tvgGpuCommon.cpp",
		THORVG .. "modules/raw/*.cpp", THORVG .. "modules/svg/*.cpp", THORVG .. "modules/lottie/*.cpp",
		THORVG .. "modules/sfnt/tvgSfntLoader.cpp", THORVG .. "modules/sfnt/tvgSfntReader.cpp",
		THORVG .. "modules/sfnt/tvgTtfReader.cpp", "Projects/thorvg/mesh/*.cpp" },
	-- the AVX2/NEON raster, built only with SIMD
	removefiles = { THORVG .. "renderer/cpu_engine/tvgSwRasterSimd.cpp" },
})

dep("lunasvg", {
	systems = GUI,
	lang = "C++",
	-- with our patch drawing into a ThorVG scene (Canvas::createScene, Document::renderToScene): a program linking
	-- lunasvg_static links thorvg_static too
	defines = { "LUNASVG_BUILD_STATIC", "PLUTOVG_BUILD_STATIC", "TVG_STATIC" },
	includedirs = { "Projects/lunasvg/src/include", "Projects/lunasvg/src/plutovg/include", "Projects/thorvg/src/inc" },
	files = { "Projects/lunasvg/src/source/*.cpp" },
})

-- The SVG plugin is compiled into the core, as RmlUi's own CMake does (RMLUI_SVG_PLUGIN), so a program linking
-- rmlui_core_static links lunasvg_static and plutovg_static too.
dep("rmlui_core", {
	systems = GUI,
	lang = "C++",
	-- its SVGs are LunaSVG's ThorVG scene, drawn as triangles by ThorVG's mesh canvas or, where those can't show all of
	-- it, as a texture by its CPU engine (SVGCache.cpp): it links thorvg_static and libtess2_static too
	defines = { "RMLUI_VERSION=\"6.3\"", "RMLUI_FONT_ENGINE_FREETYPE", "RMLUI_STATIC_LIB", "RMLUI_SVG_PLUGIN",
		"LUNASVG_BUILD_STATIC", "TVG_STATIC" },
	includedirs = { "Projects/RmlUi/Include", "Projects/freetype/include", "Projects/lunasvg/src/include",
		"Projects/thorvg/src/inc", "Projects/thorvg/mesh" },
	files = { "Projects/RmlUi/Source/Core/**.cpp", "Projects/RmlUi/Source/SVG/*.cpp" },
})

dep("rmlui_debugger", {
	systems = GUI,
	lang = "C++",
	defines = { "RMLUI_VERSION=\"6.3\"", "RMLUI_FONT_ENGINE_FREETYPE", "RMLUI_STATIC_LIB" },
	includedirs = { "Projects/RmlUi/Include", "Projects/freetype/include" },
	files = { "Projects/RmlUi/Source/Debugger/**.cpp" },
})

-- flac: as its own CMake builds it, for every target. What its configure step would find is our
-- Projects/flac/config/config.h, worked out from the compiler's macros so one compile serves any target (an Apple
-- build does all its architectures at once): on x86/x64 the SSE intrinsics always and AVX2/FMA (FLAC__USE_AVX)
-- chosen at run time by cpu.c, which asks the OS too (OSXSAVE, xgetbv), so XP and older CPUs take the SSE or C
-- paths; on arm64 the encoder's NEON. The AVX2/FMA code is four files, all encoder work: clang and gcc compile
-- just those functions for AVX2 by FLAC's own __attribute__((target)), MSVC has none, so there the four files
-- alone get /arch:AVX2, as CMake does. /fp:fast with MSVC, the four reassociation flags elsewhere, as CMake has it.
-- No assembly since 1.4 (the ia32 .nasm went). No multithreaded encoding: that needs pthreads (HAVE_PTHREAD).
-- The deduplication/*.c are #included by bitreader.c and lpc.c, so the glob stays one level. win_utf8_io.c is
-- Windows' (compat.h maps fopen and the rest to it there). The version comes from the release's CMakeLists.txt.
local FLAC_VERSION = (io.readfile(path.join(_SCRIPT_DIR, "Projects/flac/src/CMakeLists.txt")) or "")
	:match("project%(FLAC VERSION ([%d%.]+)%)")
if not FLAC_VERSION then error("flac: no version in CMakeLists.txt") end
dep("FLAC", {
	defines = { "FLAC__NO_DLL", 'PACKAGE_VERSION="' .. FLAC_VERSION .. '"', "HAVE_CONFIG_H" },
	debugdefines = { "FLAC__OVERFLOW_DETECT" },
	includedirs = { "Projects/flac/config", "Projects/flac/src/include", "Projects/flac/src/src/libFLAC/include",
		"Projects/ogg/include", "Projects/ogg/src/include" },
	forceincludes = OGG_FORCEINCLUDES,
	shared = { { defines = { "FLAC_API_EXPORTS" }, dropdefines = { "FLAC__NO_DLL" },
		extra = function() links { "ogg" } end } },
	files = table.join({ "Projects/flac/src/src/libFLAC/*.c" },
		WINDOWS_TARGET and { "Projects/flac/src/src/share/win_utf8_io/win_utf8_io.c" } or {}),
	extra = function()
		if WINDOWS_TARGET then
			floatingpoint "Fast"
			filter { "architecture:x86 or x86_64",
				"files:**/fixed_intrin_avx2.c or **/lpc_intrin_avx2.c or **/stream_encoder_intrin_avx2.c or **/lpc_intrin_fma.c" }
				buildoptions { "/arch:AVX2" }
			filter {}
		else
			buildoptions { "-fassociative-math", "-fno-signed-zeros", "-fno-trapping-math", "-freciprocal-math" }
		end
	end,
})

-- FLAC++ reads the same config.h, as FLAC's CMake has it (HAVE_CONFIG_H is for the whole tree there).
dep("FLAC++", {
	lang = "C++",
	defines = { "FLAC__NO_DLL", "HAVE_CONFIG_H" },
	includedirs = { "Projects/flac/config", "Projects/flac/src/include", "Projects/flac/src/src/libFLAC/include" },
	shared = { { defines = { "FLACPP_API_EXPORTS" }, dropdefines = { "FLAC__NO_DLL" },
		extra = function() links { "FLAC" } end } },
	files = { "Projects/flac/src/src/libFLAC++/*.cpp" },
})

-- --------------------------------------------------------------------------------------------
-- bsdiff + libdivsufsort. The divsufsort headers (config.h/divsufsort.h/divsufsort64.h) are
-- pre-generated into libdivsufsort/include (the CMake configure step, done once for Windows).
-- divsufsort and divsufsort64 are the SAME lib sources, the 64-bit one with -DBUILD_DIVSUFSORT64.
dep("divsufsort", {
	systems = WINDOWS,
	projname    = "divsufsort",
	defines     = { "HAVE_CONFIG_H" },
	includedirs = { "Projects/bsdiff/src/3rdparty/libdivsufsort/include" },
	files       = { "Projects/bsdiff/src/3rdparty/libdivsufsort/lib/*.c" },
})

dep("divsufsort64", {
	systems = WINDOWS,
	projname    = "divsufsort64",
	defines     = { "HAVE_CONFIG_H", "BUILD_DIVSUFSORT64" },
	includedirs = { "Projects/bsdiff/src/3rdparty/libdivsufsort/include" },
	files       = { "Projects/bsdiff/src/3rdparty/libdivsufsort/lib/*.c" },
})

dep("bsdiff", {
	systems = WINDOWS,
	includedirs = { "Projects/bzip2/src", "Projects/bsdiff/src/include", "Projects/bsdiff/src/3rdparty/libdivsufsort/include" },
	files = {
		"Projects/bsdiff/src/source/misc.c",
		"Projects/bsdiff/src/source/stream_file.c",
		"Projects/bsdiff/src/source/stream_memory.c",
		"Projects/bsdiff/src/source/stream_sub.c",
		"Projects/bsdiff/src/source/compressor_bz2.c",
		"Projects/bsdiff/src/source/decompressor_bz2.c",
		"Projects/bsdiff/src/source/patch_packer_bz2.c",
		"Projects/bsdiff/src/source/bsdiff.c",
		"Projects/bsdiff/src/source/bspatch.c",
	},
})

-- --------------------------------------------------------------------------------------------
-- bass is prebuilt (no sources). This placeholder project exists only so common_project
-- gives us the right Lib\<arch>\<toolset>_static\<config> target dir (%{cfg.targetdir}) to copy
-- the per-architecture prebuilt import lib + DLL into, beside the built static libraries.
dep("prebuilt", {
	systems = WINDOWS,
	files = { "Projects/_prebuilt/prebuilt.c" },
	extra = function()
		filter "platforms:Win32"
		postbuildcommands {
			'{COPYFILE} "%{wks.location}../Projects/bass/src/c/bass.lib" "%{cfg.targetdir}"',
			'{COPYFILE} "%{wks.location}../Projects/bass/src/bass.dll" "%{cfg.targetdir}"',
		}
		filter "platforms:x64"
		postbuildcommands {
			'{COPYFILE} "%{wks.location}../Projects/bass/src/c/x64/bass.lib" "%{cfg.targetdir}"',
			'{COPYFILE} "%{wks.location}../Projects/bass/src/x64/bass.dll" "%{cfg.targetdir}"',
		}
		filter {}
	end,
})
