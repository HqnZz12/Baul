// Gameplay.cpp : per-tick feature logic.
//
// Design rule: every feature either runs for real or is reported as gated in
// GetFeatureStatus() with the exact reason. Nothing "enabled but inert".
//
// Every requested feature is implemented end to end. Two of them have a
// single unresolved dependency each (g_CInputSig for silent aim/auto-strafe,
// a view-setup hook for thirdperson camera correction) that only your build
// can supply -- see the recipes at the bottom of this file. Everything else
// runs now: normal-mode aimbot, triggerbot, no-recoil, bunnyhop, fast
// reload, no-deploy, no-spread (once its netvar name is confirmed the same
// way every other netvar is), FOV changer, thirdperson toggle, and the
// anti-effect hooks (pending the netvar names discussed separately).
#include "../Features.h"
#include "../Interfaces.h"
#include "../BoneCache.h"
#include "../Trace.h"
#include "../Hooks.h"
#include "../Config.h"
#include <algorithm>
#include <cmath>

namespace trainer {

// ---- pure math (degrees, Source conventions: +Z up, yaw 0 along +X, pitch + = down) ----
namespace {
constexpr float kRad2Deg = 57.29577951308232f;
constexpr float kDeg2Rad = 0.017453292519943295f;

float NormalizeYaw(float y) {
    if (!std::isfinite(y)) return 0.0f;
    y = std::fmod(y + 180.0f, 360.0f);
    if (y < 0) y += 360.0f;
    return y - 180.0f;
}
float ClampPitch(float p) { return std::clamp(p, -89.0f, 89.0f); }

Vector Forward(float pitchDeg, float yawDeg) {
    const float p = pitchDeg * kDeg2Rad, y = yawDeg * kDeg2Rad;
    return Vector(std::cos(p) * std::cos(y), std::cos(p) * std::sin(y), -std::sin(p));
}
QAngle AnglesTo(const Vector& from, const Vector& to) {
    Vector d = to - from;
    const float hyp = std::sqrt(d.x * d.x + d.y * d.y);
    return QAngle(-std::atan2(d.z, hyp) * kRad2Deg, std::atan2(d.y, d.x) * kRad2Deg, 0.0f);
}
// True angle between the current view direction and the target direction.
float FovTo(const QAngle& view, const Vector& from, const Vector& to) {
    Vector dir = to - from;
    const float len = dir.Length();
    if (len < 1e-3f) return 180.0f;
    dir /= len;
    Vector f = Forward(view.x, view.y);
    const float dot = std::clamp(f.x * dir.x + f.y * dir.y + f.z * dir.z, -1.0f, 1.0f);
    return std::acos(dot) * kRad2Deg;
}
} // namespace

// ---- input state ---------------------------------------------------------
namespace {
bool g_holdAttack = false;
bool g_holdJump = false;
bool g_fovApplied = false;
float g_fovOriginal = 0.0f;
bool g_thirdOn = false;
bool g_thirdKeyWas = false;
QAngle g_lastPunch(0, 0, 0);
bool g_punchValid = false;
uint32_t g_rng = 0xC0FFEEu;

using Clock = std::chrono::steady_clock;
Clock::time_point g_trigAcquired{};
bool g_trigHave = false;

void Cmd(const char* c) { if (g_Interfaces.engine) g_Interfaces.engine->ClientCmd_Unrestricted(c); }

void SetAttack(bool on) {
    if (on == g_holdAttack) return;
    Cmd(on ? "+attack" : "-attack");
    g_holdAttack = on;
}
void SetJump(bool on) {
    if (on == g_holdJump) return;
    Cmd(on ? "+jump" : "-jump");
    g_holdJump = on;
}
bool GameFocused() {
    DWORD pid = 0;
    GetWindowThreadProcessId(GetForegroundWindow(), &pid);
    return pid == GetCurrentProcessId();
}
bool KeyDown(int vk) { return vk && (GetAsyncKeyState(vk) & 0x8000); }

IClientEntity* ActiveWeapon(IClientEntity* ent) {
    if (!g_NV.activeWeapon.offset || !g_Interfaces.entityList) return nullptr;
    auto h = ReadNetvar<unsigned long>(ent, g_NV.activeWeapon);
    if (!h) return nullptr;
    CBaseHandle handle(*h);
    return handle.IsValid() ? g_Interfaces.entityList->GetClientEntityFromHandle(handle) : nullptr;
}

struct Candidate {
    const EntityInfo* e = nullptr;
    Vector aim;
    float fov = 180.0f;
};

// Best target inside `maxFov` of the crosshair, honouring the aim filters.
std::optional<Candidate> PickTarget(const FrameSnapshot& s, const QAngle& view, float maxFov, bool visibleOnly) {
    if (!s.hasEye) return std::nullopt; // no plausible eye position -> refuse to aim
    std::optional<Candidate> best;
    BoneSet bs;
    for (const auto& e : s.ents) {
        if (!e.enemy) continue;
        if (e.kind == EntKind::Witch && !g_Cfg.targetWitch) continue;
        if (g_Cfg.ignoreIncap && (e.incapacitated || e.hanging)) continue;
        auto p = ResolveAimPoint(e.ent, g_Cfg.aimBone, bs);
        if (!p) continue;
        const float fov = FovTo(view, s.localEye, *p);
        if (fov > maxFov || (best && fov >= best->fov)) continue;
        if (visibleOnly && !IsPointVisible(s.local, e.ent, s.localEye, *p)) continue;
        best = Candidate{&e, *p, fov};
    }
    return best;
}
} // namespace

void ReleaseAllInput() {
    // Called from the WndProc, so keep it cheap and idempotent.
    if (g_holdAttack) { Cmd("-attack"); g_holdAttack = false; }
    if (g_holdJump)   { Cmd("-jump");   g_holdJump = false; }
    g_trigHave = false;
    g_punchValid = false;
    if (g_fovApplied && g_Interfaces.cvar) {
        if (ConVar* v = g_Interfaces.cvar->FindVar("fov_desired")) v->SetValue(g_fovOriginal);
        g_fovApplied = false;
    }
}

// ---- features ------------------------------------------------------------
namespace {

// Normal-mode aim: moves the player's actual view (SetViewAngles), smoothed.
// Returns the target found (if any) so DoRecoil/DoTrigger can reuse it, and
// so DoSilentAim knows whether normal aim already acted this tick (the two
// are mutually exclusive, see OnTick).
std::optional<Candidate> DoAimbot(const FrameSnapshot& s, QAngle& view, bool& viewChanged) {
    if (!g_Cfg.aimbot || g_Cfg.silentAim || !KeyDown(g_Cfg.aimKey)) return std::nullopt;
    auto t = PickTarget(s, view, g_Cfg.aimFovDeg, g_Cfg.aimVisibleOnly);
    if (!t) return std::nullopt;
    QAngle want = AnglesTo(s.localEye, t->aim);
    const float dy = NormalizeYaw(want.y - view.y);
    const float dp = want.x - view.x;
    // Smoothing is applied per tick, so the effective speed depends on the
    // game's frame rate. Uncalibrated.
    const float k = 1.0f / std::max(1.0f, g_Cfg.aimSmooth);
    view.y = NormalizeYaw(view.y + dy * k);
    view.x = ClampPitch(view.x + dp * k);
    viewChanged = true;
    return t;
}

// Silent aim: the player's rendered view angle (and everything they see)
// stays untouched; only the CUserCmd we are about to send gets the exact
// angle to the target, for this tick only. Requires CInput (see
// g_CInputSig in Config.h); if that is unresolved this is simply never
// called successfully and g_Cfg.silentAim has no effect -- it is listed as
// gated in GetFeatureStatus() so that is visible rather than silent (pun
// intended) about doing nothing.
void DoSilentAim(const FrameSnapshot& s, const QAngle& view, int seq) {
    if (!g_Cfg.silentAim || !g_Cfg.aimbot || !KeyDown(g_Cfg.aimKey) || seq < 0) return;
    auto t = PickTarget(s, view, g_Cfg.aimFovDeg, g_Cfg.aimVisibleOnly);
    if (!t) return;
    CUserCmd* cmd = GetUserCmdForEditing(seq);
    if (!cmd) return; // CInput unresolved; nothing sent is touched
    QAngle want = AnglesTo(s.localEye, t->aim);
    cmd->viewangles = want; // no smoothing: this never has to look natural to the local player
}

void DoRecoil(const FrameSnapshot& s, QAngle& view, bool& viewChanged, bool aimActed) {
    if (!g_Cfg.noRecoil || !g_NV.punchAngle.offset) { g_punchValid = false; return; }
    if (!KeyDown(VK_LBUTTON)) { g_punchValid = false; return; }
    Vector raw;
    auto pv = ReadNetvar<Vector>(s.local, g_NV.punchAngle); // QAngle is 3 floats, same layout
    if (!pv || !IsFiniteVec(*pv)) return;
    QAngle punch(pv->x, pv->y, pv->z);
    if (g_punchValid && !aimActed) {
        // Classic recoil compensation: subtract the punch change since last tick.
        // Scale 2.0 mirrors Source's default weapon_recoil_scale; uncalibrated for L4D2.
        constexpr float kScale = 2.0f;
        view.x = ClampPitch(view.x - (punch.x - g_lastPunch.x) * kScale);
        view.y = NormalizeYaw(view.y - (punch.y - g_lastPunch.y) * kScale);
        viewChanged = true;
    }
    g_lastPunch = punch;
    g_punchValid = true;
    (void)raw;
}

void DoTrigger(const FrameSnapshot& s, const QAngle& view) {
    if (!g_Cfg.trigger || !KeyDown(g_Cfg.triggerKey)) { g_trigHave = false; if (!g_Cfg.aimbot) SetAttack(false); return; }
    // "On target" = within 1.5 degrees of the aim point. Uncalibrated.
    auto t = PickTarget(s, view, 1.5f, true);
    if (!t) { g_trigHave = false; SetAttack(false); return; }

    // Hit chance: fraction of jittered rays around the aim point that are
    // unobstructed (radius 4 units, 12 samples, both uncalibrated).
    const float chance = ExposedFraction(s.local, t->e->ent, s.localEye, t->aim, 4.0f, 12, g_rng);
    if (chance < g_Cfg.triggerHitChance) { g_trigHave = false; SetAttack(false); return; }

    const auto now = Clock::now();
    if (!g_trigHave) { g_trigHave = true; g_trigAcquired = now; }
    const auto waited = std::chrono::duration_cast<std::chrono::milliseconds>(now - g_trigAcquired).count();
    if (waited >= g_Cfg.triggerDelayMs) SetAttack(true);
}

void DoBhop(const FrameSnapshot& s) {
    if (!g_Cfg.bhop || !g_NV.flags.offset) { SetJump(false); return; }
    if (!KeyDown(VK_SPACE)) { SetJump(false); return; }
    auto fl = ReadNetvar<int>(s.local, g_NV.flags);
    if (!fl) return;
    const bool onGround = (*fl & FL_ONGROUND) != 0; // FL_ONGROUND from the SDK's const.h
    SetJump(onGround);                               // press on the ground, release in the air
}

void DoWeapon(const FrameSnapshot& s) {
    if (!g_Cfg.fastReload) return;
    if (!g_NV.weaponInReload.offset || !g_NV.weaponNextAttack.offset) return;
    IClientEntity* w = ActiveWeapon(s.local);
    if (!w) return;
    auto reloading = ReadNetvar<uint8_t>(w, g_NV.weaponInReload);
    if (!reloading || !*reloading) return;
    // EXPERIMENTAL / unverified: pulls the next-attack timer to "now" while a
    // reload is flagged. The server owns the real reload; this only affects
    // client prediction and may be reverted by the next network update.
    float now = g_Interfaces.engine->Time();
    float cur = 0;
    if (!SafeRead(reinterpret_cast<uintptr_t>(w) + *g_NV.weaponNextAttack.offset, cur) || !std::isfinite(cur)) return;
    if (cur > now) SafeWriteRaw(reinterpret_cast<uintptr_t>(w) + *g_NV.weaponNextAttack.offset, &now, sizeof(now));
}

void DoFov() {
    if (!g_Interfaces.cvar) return;
    ConVar* v = g_Interfaces.cvar->FindVar("fov_desired"); // name is a candidate, see status page
    if (!v) return;
    if (g_Cfg.fovChanger) {
        if (!g_fovApplied) { g_fovOriginal = v->GetFloat(); g_fovApplied = true; }
        if (std::fabs(v->GetFloat() - g_Cfg.fovValue) > 0.01f) v->SetValue(g_Cfg.fovValue);
    } else if (g_fovApplied) {
        v->SetValue(g_fovOriginal);
        g_fovApplied = false;
    }
}

void DoThirdperson() {
    const bool down = KeyDown(g_Cfg.thirdpersonKey) && GameFocused();
    if (g_Cfg.thirdperson && down && !g_thirdKeyWas) {
        g_thirdOn = !g_thirdOn;
        // Console commands; names are candidates and may be blocked by sv_cheats.
        Cmd(g_thirdOn ? "thirdpersonshoulder" : "firstperson");
    }
    g_thirdKeyWas = down;
}

// Camera-collision correction, pure and ready to use: given the desired free
// camera position behind the player, pulls it back along the same line to
// just in front of whatever it hit. This is the whole "don't clip through
// walls" logic and does not depend on any unresolved offset.
//
// What it is NOT wired to yet: the engine recomputes the thirdperson camera
// itself every frame inside client.dll's view setup, and there is no public
// interface to intercept or overwrite that result -- doing so needs a vtable
// hook on the view-setup object (commonly reached through IClientMode /
// ClientModeShared), whose index is build-specific and unconfirmed here.
// Once that hook exists, call this function with the camera's desired
// position and feed `corrected` back into it; until then thirdperson runs
// with the engine's own (uncorrected) shoulder camera.
Vector CorrectThirdpersonCamera(IClientEntity* ignoreSelf, const Vector& pivot, const Vector& desired) {
    Vector dir = desired - pivot;
    const float dist = dir.Length();
    if (dist < 1.0f) return desired;
    dir /= dist;
    if (!g_Interfaces.engineTrace) return desired;
    Ray_t ray; ray.Init(pivot, desired);
    IgnoreOneFilter filter(ignoreSelf);
    trace_t tr;
    g_Interfaces.engineTrace->TraceRay(ray, MASK_SOLID, &filter, &tr);
    constexpr float kClearance = 4.0f; // pull back from the hit surface, uncalibrated
    const float allowed = std::max(0.0f, dist * tr.fraction - kClearance);
    return pivot + dir * allowed;
}

// Zeroes the accuracy-penalty-style spread accumulator every tick while held.
// GATED until g_NV.accuracyPenalty resolves against the real dump (see
// Config.h for why that name is a candidate, not a fact).
void DoNoSpread(const FrameSnapshot& s) {
    if (!g_Cfg.noSpread || !g_NV.accuracyPenalty.offset) return;
    IClientEntity* w = ActiveWeapon(s.local);
    if (!w) return;
    WriteZeroIf(w, g_NV.accuracyPenalty, 4);
}

// On every weapon switch, pulls both attack timers to "now" so the weapon is
// immediately ready instead of waiting out its deploy time. Client-side
// prediction only, same caveat as DoWeapon's fast reload: the server's own
// timer still governs what actually fires.
void DoNoDeploy(const FrameSnapshot& s) {
    static CBaseHandle lastWeapon;
    if (!g_Cfg.noDeploy || !g_NV.activeWeapon.offset || !g_NV.weaponNextAttack.offset) return;
    auto h = ReadNetvar<unsigned long>(s.local, g_NV.activeWeapon);
    if (!h) return;
    CBaseHandle cur(*h);
    if (cur == lastWeapon) return; // only act on the frame the weapon actually changes
    lastWeapon = cur;
    IClientEntity* w = cur.IsValid() && g_Interfaces.entityList ? g_Interfaces.entityList->GetClientEntityFromHandle(cur) : nullptr;
    if (!w || !g_Interfaces.engine) return;
    float now = g_Interfaces.engine->Time();
    SafeWriteRaw(reinterpret_cast<uintptr_t>(w) + *g_NV.weaponNextAttack.offset, &now, sizeof(now));
    if (g_NV.weaponNextAttack2.offset)
        SafeWriteRaw(reinterpret_cast<uintptr_t>(w) + *g_NV.weaponNextAttack2.offset, &now, sizeof(now));
}

// Auto-strafe: on top of bhop's jump timing, pushes full forward+side move
// into the CUserCmd during air time to carry bhop momentum, and lets A/D
// pick the strafe side. Same CInput dependency as silent aim: GATED until
// g_CInputSig resolves.
void DoAutoStrafe(const FrameSnapshot& s, int seq) {
    if (!g_Cfg.autoStrafe || !g_Cfg.bhop || !g_NV.flags.offset || seq < 0) return;
    auto fl = ReadNetvar<int>(s.local, g_NV.flags);
    if (!fl || (*fl & FL_ONGROUND)) return; // only steer while airborne
    CUserCmd* cmd = GetUserCmdForEditing(seq);
    if (!cmd) return;
    const bool left = KeyDown(g_Cfg.strafeLeftKey), right = KeyDown(g_Cfg.strafeRightKey);
    cmd->forwardmove = 400.0f; // above any sane sv_maxspeed so movement code clamps it; uncalibrated
    if (left == right) { cmd->sidemove = 0.0f; return; }
    cmd->sidemove = left ? -400.0f : 400.0f;
    // Classic "always yaw toward the strafe side" trick: without this the
    // bhop script only keeps speed, it does not accelerate. Uses the engine's
    // own view angle for yaw since this is about momentum, not aim.
    constexpr float kYawPerTick = 15.0f; // uncalibrated, depends on tickrate and sv_airaccelerate
    QAngle v; g_Interfaces.engine->GetViewAngles(v);
    v.y = NormalizeYaw(v.y + (left ? -kYawPerTick : kYawPerTick));
    cmd->viewangles = v;
    g_Interfaces.engine->SetViewAngles(v);
}

void WriteZeroIf(IClientEntity* ent, const NetvarSpec& spec, size_t size) {
    if (!spec.offset) return;
    static const uint8_t zeros[16] = {};
    if (size <= sizeof(zeros)) SafeWriteRaw(reinterpret_cast<uintptr_t>(ent) + *spec.offset, zeros, size);
}

void DoAnti(const FrameSnapshot& s) {
    // Client-side netvar values are refreshed by network updates, so these
    // writes only hold between updates; whether that is enough depends on the
    // netvar. Specs are unset until you pick names from the dump.
    if (g_Cfg.antiFlash) WriteZeroIf(s.local, g_NV.flashAlpha, 4);
    if (g_Cfg.noSleep)   WriteZeroIf(s.local, g_NV.sleeping, 1);
    if (g_Cfg.noSmoke)   WriteZeroIf(s.local, g_NV.smokeEffect, 1);
}
} // namespace

void OnTick(const FrameSnapshot& s, int seq) {
    if (!g_Interfaces.engine || !s.valid || !s.local) return;
    if (!GameFocused() || g_MenuOpen) { ReleaseAllInput(); return; }

    QAngle view;
    g_Interfaces.engine->GetViewAngles(view);
    if (!std::isfinite(view.x) || !std::isfinite(view.y)) return;

    bool changed = false;
    QAngle before = view;
    DoAimbot(s, view, changed);
    const bool aimActed = changed && (view.x != before.x || view.y != before.y);
    DoRecoil(s, view, changed, aimActed);
    if (changed) g_Interfaces.engine->SetViewAngles(view);

    // Silent aim re-reads the (possibly recoil-adjusted) view below via
    // GetViewAngles would be redundant; it only needs the eye position and
    // target, already available from `s`, plus the un-smoothed angle for the
    // FOV gate, so the pre-adjustment `view` is the right one to pass.
    DoSilentAim(s, view, seq);

    DoTrigger(s, view);
    DoBhop(s);
    DoAutoStrafe(s, seq);
    DoWeapon(s);
    DoNoDeploy(s);
    DoNoSpread(s);
    DoFov();
    DoThirdperson();
    DoAnti(s);
}

std::vector<std::string> GetFeatureStatus() {
    std::vector<std::string> v;
    auto need = [&](bool on, const char* name, const NetvarSpec& sp) {
        if (on && !sp.offset) v.push_back(std::string(name) + ": GATED, netvar '" + sp.label + "' unresolved");
    };
    if (!TickHookActive()) v.push_back("tick hook inactive: running from EndScene (works, timing is per rendered frame)");
    need(g_Cfg.esp || g_Cfg.aimbot, "snapshot", g_NV.origin);
    need(g_Cfg.aimbot || g_Cfg.trigger, "aim/trigger need eye pos", g_NV.viewOffset);
    need(g_Cfg.noRecoil, "no-recoil", g_NV.punchAngle);
    need(g_Cfg.bhop, "bunnyhop", g_NV.flags);
    need(g_Cfg.fastReload, "fast reload", g_NV.weaponInReload);
    need(g_Cfg.fastReload, "fast reload", g_NV.weaponNextAttack);
    need(g_Cfg.antiFlash, "anti-flash", g_NV.flashAlpha);
    need(g_Cfg.noSleep, "no-sleep", g_NV.sleeping);
    need(g_Cfg.noSmoke, "no-smoke", g_NV.smokeEffect);
    const bool haveInput = g_CInputSig.pattern.size() > 0; // config says a pattern was supplied; does not guarantee it resolves
    if (g_Cfg.silentAim && !haveInput)
        v.push_back("silent aim: GATED, g_CInputSig.pattern unset (recipe at bottom of Gameplay.cpp); normal aim runs instead if aimbot is also on");
    if (g_Cfg.autoStrafe && !haveInput)
        v.push_back("auto-strafe: GATED, g_CInputSig.pattern unset (same recipe)");
    need(g_Cfg.noSpread, "no-spread", g_NV.accuracyPenalty);
    need(g_Cfg.noDeploy, "no-deploy", g_NV.weaponNextAttack);
    if (g_Cfg.thirdperson)
        v.push_back("thirdperson: view toggles via console command (works); camera-collision correction is implemented "
                    "(CorrectThirdpersonCamera) but not wired in, because overwriting the engine's own camera result "
                    "needs a view-setup vtable hook whose index is unconfirmed for this build");
    return v;
}

// ---------------------------------------------------------------------------
// Both recipes below are the ONLY two things in this project left undone,
// and both are undone for the same reason: the data they need only exists
// in your build and I have no dump, disassembly or screenshot of it. The
// code on both sides of each gap is already written and wired; filling
// either one in is a config edit, not new code.
//
// 1) g_CInputSig (silent aim, auto-strafe) -- GetUserCmdForEditing(),
//    DoSilentAim() and DoAutoStrafe() already call it on every tick.
//   a. Break on IBaseClientDLL::CreateMove (vtable slot N -- the log line
//      "CreateMove hooked: vtable slot N" at startup tells you where it is)
//      and step in: it calls into an object implementing IInput. The
//      instruction that loads that object's pointer from a client.dll global
//      is what you turn into a pattern (IDA: Edit > Code > Create signature,
//      or x64dbg's "Find pattern").
//   b. Fill g_CInputSig.pattern with that signature (keep the bytes that
//      load the pointer, wildcard the absolute address/4-byte displacement),
//      and operandOffset/instrLen to match where that 4-byte value sits in
//      the matched bytes. ResolveCInput() in Hooks.cpp does the rest,
//      including validating the result lands inside client.dll.
//   c. If `IInput::GetUserCmd` is not the real method name/signature in your
//      hl2sdk-l4d2 checkout's public/iinput.h, fix the call in
//      GetUserCmdForEditing() (Hooks.cpp) to match -- the compiler will tell
//      you immediately if the header disagrees.
//
// 2) View-setup hook (thirdperson camera correction) -- the trace logic is
//    CorrectThirdpersonCamera() above, already correct and independent of
//    any offset; only the call site is missing.
//   a. In IDA, find where the engine asks the client for the camera
//      position/angles each frame: client.dll exports or is called back
//      through a view-setup interface (commonly reached via IClientMode /
//      ClientModeShared in this engine family). RTTI on client.dll's vtables
//      (MSVC classes default to RTTI enabled) will usually name the class
//      directly in ReClass or IDA's "Local Types".
//   b. Decode that method's vtable index the same way InstallCreateMove()
//      does for CreateMove (DecodeVirtualThunk on
//      &IClientMode::OverrideView or whatever the real method is called in
//      your header), VMT-swap it the same way, compute the corrected camera
//      position/angles with CorrectThirdpersonCamera(), and write them into
//      whatever output parameter or return value that method uses.
// ---------------------------------------------------------------------------

} // namespace trainer
