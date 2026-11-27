// Trace.h
//
// Line-of-sight helpers over IEngineTrace::TraceRay. Uses only the public
// SDK interface, so there is no offset or vtable index of ours involved:
// the compiler dispatches through the real IEngineTrace declaration from
// hl2sdk-l4d2.
//
// Limitation (stated, not hidden): "visible" means the ray from the eye to
// the target point travelled >= kVisibleFraction of its length without
// hitting world geometry or any entity other than the two we ignore. It
// does not identify WHICH entity blocked the ray (that needs the client-side
// m_pEnt on the trace, which depends on game/client headers we don't pull in).
#pragma once
#include "Common.h"
#include "bspflags.h"   // MASK_SHOT, MASK_SOLID; path assumed under hl2sdk public/, confirm on first build
#include "gametrace.h"  // trace_t / CGameTrace / CTraceFilter

namespace trainer {

constexpr float kVisibleFraction = 0.97f;

// Pure helper, testable without the game: random point inside a sphere.
Vector JitterInSphere(const Vector& center, float radius, uint32_t& rngState);

// Exposed for callers that need a raw TraceRay with one entity excluded
// (e.g. camera-collision correction), not just the visible/not-visible
// question below.
class IgnoreOneFilter : public CTraceFilter {
public:
    explicit IgnoreOneFilter(IHandleEntity* a) : m_a(a) {}
    bool ShouldHitEntity(IHandleEntity* ent, int /*contentsMask*/) override { return ent != m_a; }
private:
    IHandleEntity* m_a;
};

bool IsPointVisible(IClientEntity* ignoreA, IClientEntity* ignoreB,
                    const Vector& from, const Vector& to);

// Fraction (0..1) of `samples` rays aimed at random points within `radius`
// of `aimPoint` that are unobstructed. This is the triggerbot's "hit chance":
// an approximation of how much of the target area is actually exposed.
float ExposedFraction(IClientEntity* ignoreA, IClientEntity* ignoreB,
                      const Vector& from, const Vector& aimPoint,
                      float radius, int samples, uint32_t& rngState);

} // namespace trainer
