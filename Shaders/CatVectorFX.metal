#include <metal_stdlib>
using namespace metal;

struct SDFUniforms {
    float4 gridBounds;
    int4 counts;
    float4 blendParams;
    float4 earTips;
    float4 shadowOrigin;
    float4 colorsFur;
    float4 colorsRim;
    float4 colorsSticker;
    float4 viewScale;
    float4 drawFlags;
    float4 totalBounds;
    float4 shadowBounds;
};

struct VectorVertex {
    float2 pos;
    float2 uv;
    float4 color;
    float4 flags; // x = clipToBody (0/1)
};

struct VecOut {
    float4 pos [[position]];
    float2 sdfUV;
    float4 color;
    float clipToBody;
};

vertex VecOut vector_fx_vs(
    uint vid [[vertex_id]],
    constant VectorVertex *verts [[buffer(0)]],
    constant SDFUniforms &u [[buffer(1)]]
) {
    VectorVertex v = verts[vid];
    float2 ndc;
    ndc.x = (v.pos.x - u.viewScale.z) / u.viewScale.x;
    ndc.y = -(v.pos.y - u.viewScale.w) / u.viewScale.y;

    float2 gridSize = float2(u.counts.zw) * u.gridBounds.z;
    float2 sdfUV = (v.pos - u.gridBounds.xy) / gridSize;

    VecOut o;
    o.pos = float4(ndc, 0.0f, 1.0f);
    o.sdfUV = sdfUV;
    o.color = v.color;
    o.clipToBody = v.flags.x;
    return o;
}

fragment float4 vector_fx_fs(
    VecOut in [[stage_in]],
    texture2d<float, access::sample> sdfTex [[texture(0)]]
) {
    float a = in.color.a;
    if (in.clipToBody > 0.5f) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        if (in.sdfUV.x < 0.0f || in.sdfUV.x > 1.0f || in.sdfUV.y < 0.0f || in.sdfUV.y > 1.0f) {
            return float4(0.0f);
        }
        float d = sdfTex.sample(s, in.sdfUV).r;
        float aa = max(0.08f, fwidth(d) * 0.75f);
        float clipA = clamp(0.5f - d / (2.0f * aa), 0.0f, 1.0f);
        a *= clipA;
    }
    return float4(in.color.rgb * a, a);
}
