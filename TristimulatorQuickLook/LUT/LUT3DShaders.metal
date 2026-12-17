//
//  LUT3DShaders.metal
//  TristimulatorQuickLook
//
//  Lattice for the 3D LUT Quick Look preview (QLLUT3DMetalView): opaque
//  anti-aliased points at the lattice vertices plus the connecting mesh.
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
    float4 params;   // x = width in points, y = 1 for reference box edges (coloured by boxColor)
};

struct LUT3DViewUniforms {
    float2 viewportSize;   // drawable size in pixels
    float  pointScale;     // backing scale factor (points → pixels)
    float  pointSize;      // vertex point diameter in points
    float4 boxColor;       // reference box colour (light / dark appearance)
    float  meshAlpha;      // connecting-mesh opacity (density adaptive)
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
    out.color = (l.params.y > 0.5) ? u.boxColor : (useB ? colB : colA);
    return out;
}

fragment float4 lut3DLineFragment(LUT3DLineOut in [[stage_in]]) {
    // Premultiplied output (pipeline blends one / oneMinusSourceAlpha).
    return float4(in.color.rgb * in.color.a, in.color.a);
}

// ---------------------------------------------------------------------------
// Vertex points: opaque discs at the displayed lattice intersections.
// ---------------------------------------------------------------------------

struct LUT3DPoint {
    float4 position;   // xyz (LUT output space)
    float4 color;      // straight RGBA
};

struct LUT3DPointOut {
    float4 position [[position]];
    float4 color;
    float  size [[point_size]];
};

vertex LUT3DPointOut lut3DPointVertex(
    uint vid [[vertex_id]],
    const device LUT3DPoint* points    [[buffer(0)]],
    constant float4x4& mvp             [[buffer(1)]],
    constant LUT3DViewUniforms& u      [[buffer(2)]]
) {
    LUT3DPointOut out;
    if (points[vid].position.w == 0.0) {          // non-finite sample: cull
        out.position = float4(0.0, 0.0, -1.0, 1.0);
        out.color = float4(0.0);
        out.size = 1.0;
        return out;
    }
    out.position = mvp * float4(points[vid].position.xyz, 1.0);
    out.color    = points[vid].color;
    out.size     = u.pointSize * u.pointScale;
    return out;
}

struct LUT3DPointFrag {
    float4 color [[color(0)]];
    uint   mask  [[sample_mask]];
};

fragment LUT3DPointFrag lut3DPointFragment(
    LUT3DPointOut in [[stage_in]],
    float2 pc [[point_coord]]
) {
    // Opaque disc: fragments outside the circle are discarded so the quad's corners
    // never write depth. The anti-aliased edge becomes an MSAA sample mask rather
    // than alpha, so every written sample is fully opaque (colour and depth agree)
    // and nearer points occlude farther ones cleanly after the resolve.
    float d = length(pc - 0.5);
    if (d > 0.5) discard_fragment();
    float aa = max(fwidth(d), 1e-4);
    float a = 1.0 - smoothstep(0.5 - aa, 0.5, d);
    uint n = uint(clamp(round(a * 4.0), 0.0, 4.0));
    if (n == 0u) discard_fragment();
    LUT3DPointFrag out;
    out.color = float4(in.color.rgb, 1.0);
    out.mask = (1u << n) - 1u;
    return out;
}

// ---------------------------------------------------------------------------
// Mesh: indexed 1-pixel .line primitives between neighbouring samples, drawn
// from the same vertex buffer as the points, at a faint density-adaptive
// opacity (u.meshAlpha) so the points stay dominant.
// ---------------------------------------------------------------------------

struct LUT3DMeshOut {
    float4 position [[position]];
    float4 color;
};

vertex LUT3DMeshOut lut3DMeshVertex(
    uint vid [[vertex_id]],
    const device LUT3DPoint* points    [[buffer(0)]],
    constant float4x4& mvp             [[buffer(1)]],
    constant LUT3DViewUniforms& u      [[buffer(2)]]
) {
    LUT3DMeshOut out;
    out.position = mvp * float4(points[vid].position.xyz, 1.0);
    out.color    = float4(points[vid].color.rgb, u.meshAlpha);
    return out;
}

fragment float4 lut3DMeshFragment(LUT3DMeshOut in [[stage_in]]) {
    return float4(in.color.rgb * in.color.a, in.color.a);   // premultiplied
}
