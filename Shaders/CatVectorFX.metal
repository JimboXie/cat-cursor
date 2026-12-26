#include <metal_stdlib>
#include "CatSharedTypes.h"
using namespace metal;

struct VecClipOut {
    float4 pos [[position]];
    float2 sdfUV;
    float4 color;
    float clipToBody;
};

struct VecPlainOut {
    float4 pos [[position]];
    float4 color;
};

// 受猫本体 SDF 裁剪的矢量管线（橘猫条纹）
vertex VecClipOut vector_fx_vs(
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

    VecClipOut o;
    o.pos = float4(ndc, 0.0f, 1.0f);
    o.sdfUV = sdfUV;
    o.color = float4(v.color) * (1.0f / 255.0f);
    o.clipToBody = float(v.flags & 1u);
    return o;
}

fragment float4 vector_fx_fs(
    VecClipOut in [[stage_in]],
    texture2d<float, access::sample> sdfTex [[texture(0)]]
) {
    float a = in.color.a;
    if (in.clipToBody > 0.5f) {
        if (in.sdfUV.x < 0.0f || in.sdfUV.x > 1.0f || in.sdfUV.y < 0.0f || in.sdfUV.y > 1.0f) {
            discard_fragment();
        }
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float d = sdfTex.sample(s, in.sdfUV).r;
        float aa = max(0.08f, fwidth(d) * 0.75f);
        float clipA = clamp(0.5f - d / (2.0f * aa), 0.0f, 1.0f);
        a *= clipA;
        if (a <= 0.001f) discard_fragment();
    }
    return float4(in.color.rgb * a, a);
}

// 极简无裁剪矢量管线（backFX / 五官 / frontFX，零纹理采样零 fwidth 分支）
vertex VecPlainOut vector_fx_plain_vs(
    uint vid [[vertex_id]],
    constant VectorVertex *verts [[buffer(0)]],
    constant SDFUniforms &u [[buffer(1)]]
) {
    VectorVertex v = verts[vid];
    float2 ndc;
    ndc.x = (v.pos.x - u.viewScale.z) / u.viewScale.x;
    ndc.y = -(v.pos.y - u.viewScale.w) / u.viewScale.y;

    VecPlainOut o;
    o.pos = float4(ndc, 0.0f, 1.0f);
    o.color = float4(v.color) * (1.0f / 255.0f);
    return o;
}

fragment float4 vector_fx_plain_fs(VecPlainOut in [[stage_in]]) {
    float a = in.color.a;
    return float4(in.color.rgb * a, a);
}
