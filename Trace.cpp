#include "Trace.h"
#include "Interfaces.h"

namespace trainer {

namespace {
// Skips up to two entities (the shooter and the target). IgnoreOneFilter
// (one entity) is declared in Trace.h for reuse outside this file.
class IgnoreTwoFilter : public CTraceFilter {
public:
    IgnoreTwoFilter(IHandleEntity* a, IHandleEntity* b) : m_a(a), m_b(b) {}
    bool ShouldHitEntity(IHandleEntity* ent, int /*contentsMask*/) override {
        return ent != m_a && ent != m_b;
    }
private:
    IHandleEntity* m_a;
    IHandleEntity* m_b;
};

uint32_t NextRand(uint32_t& s) { // xorshift32
    s ^= s << 13; s ^= s >> 17; s ^= s << 5;
    return s;
}
float Rand01(uint32_t& s) { return (NextRand(s) & 0xFFFFFF) / float(0x1000000); }
} // namespace

Vector JitterInSphere(const Vector& c, float radius, uint32_t& rng) {
    if (rng == 0) rng = 0x9E3779B9u;
    for (int i = 0; i < 16; ++i) { // rejection sampling, bounded
        float x = Rand01(rng) * 2 - 1, y = Rand01(rng) * 2 - 1, z = Rand01(rng) * 2 - 1;
        if (x * x + y * y + z * z <= 1.0f)
            return Vector(c.x + x * radius, c.y + y * radius, c.z + z * radius);
    }
    return c;
}

bool IsPointVisible(IClientEntity* a, IClientEntity* b, const Vector& from, const Vector& to) {
    if (!g_Interfaces.engineTrace) return false;
    Ray_t ray;
    ray.Init(from, to);
    IgnoreTwoFilter filter(a, b);
    trace_t tr;
    g_Interfaces.engineTrace->TraceRay(ray, MASK_SHOT, &filter, &tr);
    return !tr.startsolid && tr.fraction >= kVisibleFraction;
}

float ExposedFraction(IClientEntity* a, IClientEntity* b, const Vector& from,
                      const Vector& aimPoint, float radius, int samples, uint32_t& rng) {
    if (samples <= 0 || samples > 64) return 0.0f; // bound the work per frame
    int ok = 0;
    for (int i = 0; i < samples; ++i)
        if (IsPointVisible(a, b, from, JitterInSphere(aimPoint, radius, rng))) ++ok;
    return float(ok) / float(samples);
}

} // namespace trainer
