#include "Config.h"

namespace trainer {

NetvarSet g_NV;
ClassNames g_Classes;
Settings g_Cfg;
CInputSig g_CInputSig;

void NetvarSet::ResolveAll(const NetvarManager& nm) {
    NetvarSpec* list[] = { &origin, &team, &health, &lifeState, &flags, &viewOffset,
        &punchAngle, &activeWeapon, &incapacitated, &hangingLedge, &weaponNextAttack,
        &weaponNextAttack2, &weaponInReload, &accuracyPenalty, &flashAlpha, &sleeping, &smokeEffect };
    for (auto* s : list) {
        if (s->prop.empty() || s->candidateTables.empty()) {
            TR_LOG("netvar %-18s UNSET (no name configured, fill from netvars.txt)", s->label);
            continue;
        }
        if (s->Resolve(nm))
            TR_LOG("netvar %-18s OK    offset=%d", s->label, *s->offset);
        else
            TR_LOG("netvar %-18s MISSING (%s not in candidate tables) -> dependent features gated", s->label, s->prop.c_str());
    }
}

} // namespace trainer
