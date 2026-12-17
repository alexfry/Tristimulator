//
//  LUT3DShaders.metal
//  TristimulatorQuickLook
//
//  Wireframe lattice for the 3D LUT Quick Look preview (QLLUT3DMetalView).
//  Same approach as Scope3D.metal's marker lines: one instance per segment,
//  expanded to a 4-vertex triangle strip perpendicular to the projected
//  segment in screen space, with near-plane clipping. Colours interpolate
//  from endpoint A to endpoint B so lattice lines carry each sample's output RGB.
//

#include <metal_stdlib>
using namespace metal;

struct LUT3DLine {
    float4 a;        // xyz endpoint A (LUT output space)
    float4 b;        // xyz endpoint B
    float4 colorA;   // straight RGBA at A
    float4 colorB;   // straight RGBA at B
    float4 params;   // x = width in points
};

struct LUT3DViewUniforms {
    float2 viewportSize;   // drawable size in pixels
    float  pointScale;     // backing scale factor (points → pixels)
    float  padding;
};

struct LUT3DLineOut {
    float4 position [[position]];
    float4 color;
};

vertex LUT3DLineOut lut3DLineVertex(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    const device LUT3DLine* lines      [[buffer(0)]],
    constant float4x4& mvp             [[buffer(1)]],
    constant LUT3DViewUniforms& u      [[buffer(2)]]
) {
    LUT3DLine l = lines[iid];
    float4 ca = mvp * float4(l.a.xyz, 1.0);
    float4 cb = mvp * float4(l.b.xyz, 1.0);

    if (ca.z < 0.0 && cb.z < 0.0) {
        LUT3DLineOut culled;
        culled.position = float4(0.0, 0.0, -1.0, 1.0);
        culled.color = float4(0.0);
        return culled;
    }
    float4 colA = l.colorA;
    float4 colB = l.colorB;
    if (ca.z < 0.0) {
        float t = ca.z / (ca.z - cb.z);
        ca = mix(ca, cb, t);
        colA = mix(colA, colB, t);
    }
    if (cb.z < 0.0) {
        float t = cb.z / (cb.z - ca.z);
        cb = mix(cb, ca, t);
        colB = mix(colB, colA, t);
    }
    float wa = max(ca.w, 1e-4);
    float wb = max(cb.w, 1e-4);
    float2 halfVP = 0.5 * u.viewportSize;
    float2 sa = ca.xy / wa * halfVP;
    float2 sb = cb.xy / wb * halfVP;
    float2 dir = sb - sa;
    float len = length(dir);
    dir = (len > 1e-5) ? dir / len : float2(1.0, 0.0);
    float2 n = float2(-dir.y, dir.x);

    // Strip order: 0 = A-, 1 = B-, 2 = A+, 3 = B+
    bool useB  = (vid & 1u) != 0u;
    float side = (vid < 2u) ? -1.0 : 1.0;
    float4 c   = useB ? cb : ca;
    float  w   = useB ? wb : wa;
    float2 off = n * side * (l.params.x * u.pointScale * 0.5);
    c.xy += off / halfVP * w;

    LUT3DLineOut out;
    out.position = c;
    out.color = useB ? colB : colA;
    return out;
}

fragment float4 lut3DLineFragment(LUT3DLineOut in [[stage_in]]) {
    // Premultiplied output (pipeline blends one / oneMinusSourceAlpha).
    return float4(in.color.rgb * in.color.a, in.color.a);
}
