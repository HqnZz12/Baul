// Common.h
//
// Central include point. Everything else in this project includes this
// instead of pulling in Windows.h / the SDK headers directly, so there is
// one place to fix include order if the vendored hl2sdk-l4d2 headers need it.
#pragma once

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <Windows.h>
#include <d3d9.h>
#include <cstdint>
#include <cstdio>
#include <string>
#include <string_view>
#include <vector>
#include <unordered_map>
#include <optional>
#include <mutex>
#include <chrono>

// ---- hl2sdk-l4d2 (vendored under third_party/hl2sdk-l4d2, see README_BUILD.md) ----
// These are Valve/AlliedModders' own public headers for this exact engine
// branch, not anything written by us. We rely on them for every interface
// and struct layout (IVEngineClient, IClientEntityList, IBaseClientDLL,
// IEngineTrace, Vector, QAngle, RecvTable/RecvProp, ...). We never
// re-declare Valve's structures ourselves; if a header is missing or a
// member has moved, build errors will show it immediately instead of
// silently producing a wrong layout.
//
// UNVERIFIED: I pulled these relative paths from how the hl2sdk tree is
// normally laid out (public/, public/engine/, game/shared/), but I have not
// opened your actual checkout of the l4d2 branch to confirm every path
// below matches file-for-file. The very first build will likely need one
// or two of these corrected to whatever `find third_party/hl2sdk-l4d2 -iname
// "<header>"` actually reports. Treat the first compile as the real source
// of truth for these paths, not this comment.
#include "interface.h"
#include "cdll_int.h"
#include "icliententitylist.h"
#include "icliententity.h"
#include "engine/iclientleafsystem.h"
#include "engine/ivmodelinfo.h"
#include "engine/IEngineTrace.h"
#include "icvar.h"
#include "convar.h"
#include "client_class.h"
#include "dt_recv.h"
#include "mathlib/vector.h"
#include "../game/shared/usercmd.h"
// UNVERIFIED (see the CInput note in Config.h / Hooks.cpp): assumes hl2sdk's
// public/iinput.h declares an abstract IInput with a GetUserCmd(int) method
// in this engine branch, so the real vtable slot comes from the header
// rather than a count of ours. If this header or method isn't there under
// that name, silent aim / auto-strafe simply fail to compile instead of
// silently resolving to the wrong slot -- fix the include/method name from
// what your checkout actually has.
#include "iinput.h"

namespace trainer {

// Logging goes to both OutputDebugString (visible in DebugView / a debugger
// attached to the game process) and a log file next to the DLL, because by
// the time something goes wrong you usually don't have a debugger attached
// yet.
void LogLine(const char* fmt, ...);

#define TR_LOG(...) ::trainer::LogLine(__VA_ARGS__)

} // namespace trainer
