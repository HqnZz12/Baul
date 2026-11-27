// Config.h
//
// Two things live here:
//  1. Settings (toggles, FOV, smoothing, colors, hotkeys). Plain data.
//  2. NetvarSpec: the table/prop NAMES each feature needs. Names are
//     candidates, not facts. At startup each spec is resolved against the
//     live netvar tree (NetvarManager). If no candidate table contains the
//     prop, the spec stays "unset" (std::nullopt, distinct from a real 0)
//     and every feature that needs it is gated off with a log line.
//
// Provenance: only DT_BaseEntity::m_vecOrigin was seen by me in a public
// L4D2 netprop dump (Valve Developer Community page). All other names are
// CANDIDATES from general Source-engine conventions and my recollection of
// L4D2; they are unverified for build 2.2.4.3. Run the built-in dumper
// (F9 or the menu button, writes netvars.txt next to the DLL) and fix any
// spec the log reports as unresolved.
#pragma once
#include "Common.h"
#include "NetvarManager.h"

namespace trainer {

struct NetvarSpec {
    const char* label;                       // for logs and the menu status page
    std::vector<std::string> candidateTables; // tried in order
    std::string prop;
    std::optional<int> offset;               // nullopt = unresolved

    bool Resolve(const NetvarManager& nm) {
        for (auto& t : candidateTables)
            if (auto o = nm.GetOffset(t, prop)) { offset = o; return true; }
        offset.reset();
        return false;
    }
};

struct NetvarSet {
    // Candidates, see provenance note above.
    NetvarSpec origin      {"origin",      {"DT_BaseEntity"}, "m_vecOrigin", {}};
    NetvarSpec team        {"team",        {"DT_BaseEntity"}, "m_iTeamNum", {}};
    NetvarSpec health      {"health",      {"DT_BaseEntity", "DT_BasePlayer", "DT_BaseCombatCharacter", "DT_TerrorPlayer"}, "m_iHealth", {}};
    NetvarSpec lifeState   {"lifeState",   {"DT_BasePlayer", "DT_TerrorPlayer"}, "m_lifeState", {}};
    NetvarSpec flags       {"flags",       {"DT_BasePlayer", "DT_TerrorPlayer"}, "m_fFlags", {}};
    NetvarSpec viewOffset  {"viewOffset",  {"DT_BasePlayer", "DT_LocalPlayerExclusive"}, "m_vecViewOffset[0]", {}};
    NetvarSpec punchAngle  {"punchAngle",  {"DT_BasePlayer", "DT_LocalPlayerExclusive"}, "m_vecPunchAngle", {}};
    NetvarSpec activeWeapon{"activeWeapon",{"DT_BaseCombatCharacter", "DT_BasePlayer"}, "m_hActiveWeapon", {}};
    NetvarSpec incapacitated{"incapacitated",{"DT_TerrorPlayer"}, "m_isIncapacitated", {}};
    NetvarSpec hangingLedge{"hangingLedge",{"DT_TerrorPlayer"}, "m_isHangingFromLedge", {}};
    // Weapon timing. Names are CANDIDATES (Source conventions), unverified for
    // this build. There is no candidate for a "deploying" state: noDeploy
    // stays gated until you find one in the dump.
    NetvarSpec weaponInReload{"weaponInReload",{"DT_BaseCombatWeapon"}, "m_bInReload", {}};
    // Accuracy penalty drives bloom/spread growth on several Source weapon
    // bases (confirmed convention on CS:S/CS:GO-family DT_BaseCombatWeapon
    // trees). Unverified for L4D2's weapon tables -- CANDIDATE only.
    NetvarSpec accuracyPenalty{"accuracyPenalty",{"DT_BaseCombatWeapon"}, "m_fAccuracyPenalty", {}};
    NetvarSpec weaponNextAttack{"weaponNextAttack",{"DT_BaseCombatWeapon"}, "m_flNextPrimaryAttack", {}};
    NetvarSpec weaponNextAttack2{"weaponNextAttack2",{"DT_BaseCombatWeapon"}, "m_flNextSecondaryAttack", {}};
    // Anti-effects: unknown names, user fills from the dump.
    // No candidate names at all for these three -- see the question in my
    // reply about what each should actually suppress before guessing where
    // to look. Left fully empty on purpose rather than filled with a guess.
    NetvarSpec flashAlpha  {"flashAlpha",  {}, "", {}};
    NetvarSpec sleeping    {"sleeping",    {}, "", {}};
    NetvarSpec smokeEffect {"smokeEffect", {}, "", {}};

    void ResolveAll(const NetvarManager& nm);
};
extern NetvarSet g_NV;

// Entity class names (ClientClass::m_pNetworkName). Candidates, matched at
// runtime against the real class list; unmatched ones are logged.
struct ClassNames {
    std::string witch   = "Witch";
    std::string infected= "Infected";      // common infected
    std::string player  = "CTerrorPlayer"; // survivors and special infected share this class in this engine branch (CANDIDATE)
};
extern ClassNames g_Classes;

enum class AimBone { Head, Neck, Chest };

struct Settings {
    // Aimbot
    bool  aimbot = false;
    float aimFovDeg = 5.0f;        // angular distance from crosshair, degrees
    float aimSmooth = 6.0f;        // 1 = snap, higher = slower. Uncalibrated.
    AimBone aimBone = AimBone::Head;
    bool  aimVisibleOnly = true;
    bool  silentAim = false;       // needs CInput, see g_CInputSig in Config.h
    bool  ignoreIncap = true;
    bool  targetWitch = false;
    int   aimKey = VK_LBUTTON;

    // Triggerbot
    bool  trigger = false;
    int   triggerDelayMs = 30;
    float triggerHitChance = 0.8f; // fraction of jittered traces that must hit
    int   triggerKey = VK_XBUTTON1;

    // ESP / radar
    bool  esp = true, espBox = true, espSkeleton = false, espName = true,
          espHealth = true, espDistance = true, espWeapon = false;
    float colTeam[4]       = {0.2f, 0.6f, 1.0f, 1.0f};
    float colEnemyVis[4]   = {0.2f, 1.0f, 0.2f, 1.0f};
    float colEnemyHid[4]   = {1.0f, 0.2f, 0.2f, 1.0f};
    bool  radar = true;
    float radarRange = 1500.0f;    // world units shown edge to edge/2
    float radarSize = 180.0f;      // pixels

    // Recoil / spread
    bool  noRecoil = false;
    bool  noSpread = false;        // zeroes accuracyPenalty netvar once resolved

    // Movement
    bool  bhop = false;
    bool  autoStrafe = false;      // needs CInput, see g_CInputSig in Config.h
    int   strafeLeftKey = 'A', strafeRightKey = 'D'; // ASCII VKs double as both

    // Weapons
    bool  fastReload = false;
    bool  noDeploy = false;        // zeroes both attack timers on weapon switch

    // View
    bool  fovChanger = false;
    float fovValue = 100.0f;
    bool  thirdperson = false;
    float thirdpersonDist = 120.0f;
    int   thirdpersonKey = VK_F6;

    // Anti
    bool  antiFlash = false, noSleep = false, noSmoke = false;

    int   menuKey = VK_INSERT;
};
extern Settings g_Cfg;

// ---------------------------------------------------------------------------
// CInput resolver config (silent aim, auto-strafe, no-spread-via-seed).
// EMPTY on purpose: no AOB signature for g_pInput was provided or verified
// for build 2.2.4.3. Fill `pattern` yourself (see the recipe at the bottom
// of features/Gameplay.cpp), rebuild, and these features activate with no
// other code changes -- OnCmd is already wired to call them.
// `pattern` is matched in client.dll; `derefToPointer` means the scan hits
// an instruction that LOADS the pointer (e.g. "A1 ? ? ? ?" / "48 8B 0D ? ? ? ?")
// rather than data holding the pointer directly, which is the overwhelmingly
// common case for a global accessed by a few bytes of code.
struct CInputSig {
    std::string pattern;   // e.g. "A1 ?? ?? ?? ?? 8B 40 04" -- UNSET
    int operandOffset = 1; // byte offset from the match start to the 4-byte operand
    // x86: the operand IS the absolute address of the global IInput* variable
    //      (one dereference of that address gives the instance pointer).
    // x64: the operand is a RIP-relative displacement; instrLen is the total
    //      length in bytes of the matched instruction, so the global
    //      variable's address = match + instrLen + operand (then one
    //      dereference as above). Ignored on x86.
    int instrLen = 7;
};
extern CInputSig g_CInputSig;

} // namespace trainer
