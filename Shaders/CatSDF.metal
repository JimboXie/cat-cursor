#include <metal_stdlib>
#include "CatSharedTypes.h"
using namespace metal;

constant float SDF_MAX_DIST = 30.0f;

inline float sminPoly(float a, float b, float k) {
    if (k <= 0.0f) return min(a, b);
    float h = max(k - fabs(a - b), 0.0f) / k;
    return min(a, b) - h * h * k * 0.25f;
}

inline float smoothstep_fast(float e0, float e1, float x) {
    float t = clamp((x - e0) / (e1 - e0), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

// 预计算 24 方向单位向量，消除 GPU 逐像素 sin/cos 开销
constant float2 DIRS_24[24] = {
    float2( 1.0000000f,  0.0000000f), float2( 0.9659258f,  0.2588190f),
    float2( 0.8660254f,  0.5000000f), float2( 0.7071068f,  0.7071068f),
    float2( 0.5000000f,  0.8660254f), float2( 0.2588190f,  0.9659258f),
    float2( 0.0000000f,  1.0000000f), float2(-0.2588190f,  0.9659258f),
    float2(-0.5000000f,  0.8660254f), float2(-0.7071068f,  0.7071068f),
    float2(-0.8660254f,  0.5000000f), float2(-0.9659258f,  0.2588190f),
    float2(-1.0000000f,  0.0000000f), float2(-0.9659258f, -0.2588190f),
    float2(-0.8660254f, -0.5000000f), float2(-0.7071068f, -0.7071068f),
    float2(-0.5000000f, -0.8660254f), float2(-0.2588190f, -0.9659258f),
    float2( 0.0000000f, -1.0000000f), float2( 0.2588190f, -0.9659258f),
    float2( 0.5000000f, -0.8660254f), float2( 0.7071068f, -0.7071068f),
    float2( 0.8660254f, -0.5000000f), float2( 0.9659258f, -0.2588190f)
};

/// 单个投影椭球在方向 (ca, sa) 上的支撑函数值
inline float ellipseSupport(const thread EllipsoidGPU &e, float ca, float sa) {
    float hx = e.cov.x * ca + e.cov.y * sa;
    float hy = e.cov.y * ca + e.cov.z * sa;
    float r = sqrt(max(1e-8f, hx * ca + hy * sa));
    return e.centerDepthY.x * ca + e.centerDepthY.y * sa + r;
}

/// 2D 椭球连段预计算支撑距离（每帧每线段 24 方向仅计算一次，像素循环 0 次 sqrt）
kernel void sdf_precompute_supports(
    constant SDFUniforms &u [[buffer(0)]],
    constant EllipsoidGPU *ellipsoids [[buffer(1)]],
    constant SegmentGPU *segments [[buffer(2)]],
    device float *segSupports [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    int segIdx = int(gid.x);
    int dirIdx = int(gid.y);
    if (segIdx >= u.counts.y || dirIdx >= 24) return;
    SegmentGPU seg = segments[segIdx];
    EllipsoidGPU ea = ellipsoids[seg.meta.x];
    EllipsoidGPU eb = ellipsoids[seg.meta.y];
    float2 dvec = DIRS_24[dirIdx];
    float saVal = ellipseSupport(ea, dvec.x, dvec.y);
    float sbVal = ellipseSupport(eb, dvec.x, dvec.y);
    segSupports[segIdx * 24 + dirIdx] = max(saVal, sbVal) - seg.params.y;
}

/// 零 sqrt 查表版 2D 椭球连段凸包有符号距离
inline float capsuleSupportDistFast(float2 p, constant float *sup24) {
    float best = -1e9f;
    for (int i = 0; i < 24; ++i) {
        float2 dvec = DIRS_24[i];
        best = max(best, dot(p, dvec) - sup24[i]);
    }
    return best;
}

/// 3D 表面最大深度查询（按需读取字段早退，避免跳过前拷贝整块 96B EllipsoidGPU）
inline float queryDepth(float2 p, constant EllipsoidGPU *ellipsoids, int count, int skipMask) {
    float best = -1e9f;
    for (int i = 0; i < count; ++i) {
        float4 dg = ellipsoids[i].depthGrad;
        int part = int(dg.z + 0.5f);
        if ((skipMask >> part) & 1) continue;
        float4 cdy = ellipsoids[i].centerDepthY;
        float dx = p.x - cdy.x;
        float dy = p.y - cdy.y;
        if (dx * dx + dy * dy > dg.w) continue;
        float4 ic = ellipsoids[i].invCov;
        float a = 1.0f - (dx * dx * ic.x + 2.0f * dx * dy * ic.y + dy * dy * ic.z);
        if (a <= 0.0f) continue;
        float d = cdy.z + dg.x * dx + dg.y * dy + sqrt(a * ic.w);
        best = max(best, d);
    }
    return best;
}

// MARK: - Compute Pass 2: 9 部位 SDF 构建 + 柔和地面投影 + 内轮廓边掩码

kernel void sdf_build_parts(
    texture2d<float, access::write> outA [[texture(0)]],
    texture2d<float, access::write> outRim [[texture(1)]],
    constant SDFUniforms &u [[buffer(0)]],
    constant EllipsoidGPU *ellipsoids [[buffer(1)]],
    constant SegmentGPU *segments [[buffer(2)]],
    constant float *segSupports [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    int gridW = u.counts.z;
    int gridH = u.counts.w;
    if (int(gid.x) >= gridW || int(gid.y) >= gridH) return;

    float2 p = u.gridBounds.xy + (float2(gid) + 0.5f) * u.gridBounds.z;
    int elCount = u.counts.x;
    int segCount = u.counts.y;

    float mergedNoTail = SDF_MAX_DIST;
    float tailD = SDF_MAX_DIST;
    float rimMask = 0.0f;

    // 整猫 AABB 早退：跳过外围空白像素的线段 SDF 循环与内轮廓判定
    bool inBodyBox = (p.x >= u.totalBounds.x && p.x <= u.totalBounds.z &&
                      p.y >= u.totalBounds.y && p.y <= u.totalBounds.w);
    if (inBodyBox) {
        float partD[9];
        for (int i = 0; i < 9; ++i) partD[i] = SDF_MAX_DIST;

        for (int s = 0; s < segCount; ++s) {
            SegmentGPU seg = segments[s];
            if (p.x < seg.bounds.x || p.x > seg.bounds.z || p.y < seg.bounds.y || p.y > seg.bounds.w) {
                continue;
            }
            int part = seg.meta.z;
            float cur = partD[part];
            if (cur < -7.0f) continue;
            float d = capsuleSupportDistFast(p, segSupports + s * 24);
            partD[part] = sminPoly(cur, d, seg.params.x);
        }

        // 部位平滑合并顺序
        float dBody = partD[0];
        float dE = sminPoly(dBody, partD[6], 4.0f);
        float legBlend = u.blendParams.x;
        for (int leg = 1; leg <= 4; ++leg) {
            dE = min(dE, sminPoly(dBody, partD[leg], legBlend));
        }
        float headEar = sminPoly(partD[6], min(partD[7], partD[8]), u.blendParams.y);
        mergedNoTail = min(dE, headEar);
        tailD = partD[5];

        // 内轮廓边缘遮挡判定（耳尖距离惰性计算）
        float rimW = max(1.35f, u.drawFlags.y * 1.45f);
        if (mergedNoTail < 0.0f && u.drawFlags.z > 0.5f) {
            float innerFade = smoothstep_fast(0.0f, 1.8f, -mergedNoTail);
            for (int pt = 1; pt <= 8; ++pt) {
                float pd = partD[pt];
                if (pd >= 0.0f || pd < -(rimW + 0.8f)) continue;
                float selfD = queryDepth(p, ellipsoids, elCount, ~(1 << pt));
                if (selfD < -1e7f) continue;
                int skipMask = (1 << pt);
                float eLo = 0.6f, eHi = 3.2f;
                if (pt == 6) {
                    skipMask |= (1 << 7) | (1 << 8);
                    eLo = 0.8f; eHi = 4.6f;
                } else if (pt >= 7) {
                    skipMask |= (1 << 6);
                    eLo = 4.5f; eHi = 13.0f;
                }
                float behindD = queryDepth(p, ellipsoids, elCount, skipMask);
                if (behindD > -1e7f && behindD < selfD + 0.6f) {
                    float k = smoothstep_fast(eLo, eHi, selfD - behindD) * innerFade;
                    if (u.drawFlags.w > 0.5f) {
                        if (pt == 7) k *= (1.0f - smoothstep_fast(7.0f, 15.0f, length(p - u.earTips.xy)));
                        if (pt == 8) k *= (1.0f - smoothstep_fast(7.0f, 15.0f, length(p - u.earTips.zw)));
                    }
                    float edgeFade = smoothstep_fast(rimW + 0.4f, 0.2f, -pd);
                    rimMask = max(rimMask, k * edgeFade);
                }
            }
        }
    }

    // 地面投影透明度估算（pG 空间 AABB + 逐椭球 shadowMaxSq 精确早退）
    float sinE = max(0.1f, u.shadowOrigin.w);
    float2 pG = float2(p.x, p.y / sinE);
    float shadowCov = 0.0f;
    bool inShadowBox = (pG.x >= u.shadowBounds.x && pG.x <= u.shadowBounds.z &&
                        pG.y >= u.shadowBounds.y && pG.y <= u.shadowBounds.w);
    if (inShadowBox) {
        float minShadowD = 1e9f;
        for (int i = 0; i < elCount; i += 2) {
            float4 se = ellipsoids[i].shadowExtra;
            float rOverSpread = se.y;
            if (rOverSpread <= 0.0f) continue;
            float4 sp = ellipsoids[i].shadowPosCov;
            float2 dp = pG - sp.xy;
            if (dot(dp, dp) > se.z) continue;
            float qVal = dp.x * dp.x * sp.z + 2.0f * dp.x * dp.y * sp.w + dp.y * dp.y * se.x;
            float dSh = (sqrt(max(0.0f, qVal)) - 1.0f) * rOverSpread;
            minShadowD = min(minShadowD, dSh);
        }
        // 等效 8 层 [-4.5..+4.5] 渐进叠加半影
        shadowCov = smoothstep_fast(5.8f, -4.5f, minShadowD);
    }

    outA.write(float4(mergedNoTail, tailD, shadowCov, 0.0f), gid);
    outRim.write(float4(rimMask, 0.0f, 0.0f, 0.0f), gid);
}

// MARK: - Compute Pass 3（融合）: blur3x3 -> blur3x3 -> mergeTail -> blur3x3 -> rg16Float

kernel void sdf_postprocess_fused(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant SDFUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 lid [[thread_position_in_threadgroup]],
    uint2 tgid [[threadgroup_position_in_grid]]
) {
    int w = u.counts.z;
    int h = u.counts.w;
    int lx = int(lid.x);
    int ly = int(lid.y);
    int baseX = int(tgid.x) * 16;
    int baseY = int(tgid.y) * 16;

    // 1. 协作加载 22×22 共享内存（3px halo 覆盖 3 次 3×3 卷积依赖），单次读取 rgb 并缓存 tail/shadow 消除后续全局纹理读
    threadgroup float tileA[22][22];
    threadgroup float tileB[20][20];
    threadgroup float tileC[18][18];
    threadgroup float tileTail[18][18];
    threadgroup float tileShadow[16][16];

    for (int ty = ly; ty < 22; ty += 16) {
        int sy = clamp(baseY - 3 + ty, 0, h - 1);
        for (int tx = lx; tx < 22; tx += 16) {
            int sx = clamp(baseX - 3 + tx, 0, w - 1);
            float3 rgb = inTex.read(uint2(sx, sy)).rgb;
            tileA[ty][tx] = rgb.r;
            if (tx >= 2 && tx < 20 && ty >= 2 && ty < 20) {
                tileTail[ty - 2][tx - 2] = rgb.g;
            }
            if (tx >= 3 && tx < 19 && ty >= 3 && ty < 19) {
                tileShadow[ty - 3][tx - 3] = rgb.b;
            }
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // 2. 第 1 次 3×3 卷积（22×22 -> 20×20，对虚拟边界坐标 clamp 映射确保与多 Pass 边界 100% 数学等价）
    for (int ty = ly; ty < 20; ty += 16) {
        int ay = clamp(baseY - 2 + ty, 0, h - 1) - (baseY - 3);
        for (int tx = lx; tx < 20; tx += 16) {
            int ax = clamp(baseX - 2 + tx, 0, w - 1) - (baseX - 3);
            float rTop = tileA[ay - 1][ax - 1] + 2.0f * tileA[ay - 1][ax] + tileA[ay - 1][ax + 1];
            float rMid = tileA[ay    ][ax - 1] + 2.0f * tileA[ay    ][ax] + tileA[ay    ][ax + 1];
            float rBot = tileA[ay + 1][ax - 1] + 2.0f * tileA[ay + 1][ax] + tileA[ay + 1][ax + 1];
            tileB[ty][tx] = (rTop + 2.0f * rMid + rBot) * 0.0625f;
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // 3. 第 2 次 3×3 卷积 + 耳尖锐利度恢复 + 尾巴平滑并集（20×20 -> 18×18，零全局纹理读取）
    for (int ty = ly; ty < 18; ty += 16) {
        int cgY = clamp(baseY - 1 + ty, 0, h - 1);
        int by = cgY - (baseY - 2);
        for (int tx = lx; tx < 18; tx += 16) {
            int cgX = clamp(baseX - 1 + tx, 0, w - 1);
            int bx = cgX - (baseX - 2);
            float rTop = tileB[by - 1][bx - 1] + 2.0f * tileB[by - 1][bx] + tileB[by - 1][bx + 1];
            float rMid = tileB[by    ][bx - 1] + 2.0f * tileB[by    ][bx] + tileB[by    ][bx + 1];
            float rBot = tileB[by + 1][bx - 1] + 2.0f * tileB[by + 1][bx] + tileB[by + 1][bx + 1];
            float rVal = (rTop + 2.0f * rMid + rBot) * 0.0625f;

            float rawR = tileA[ty + 2][tx + 2];
            float tailG = tileTail[ty][tx];
            if (u.drawFlags.w > 0.5f) {
                float2 p = u.gridBounds.xy + (float2(cgX, cgY) + 0.5f) * u.gridBounds.z;
                float dTip = min(length(p - u.earTips.xy), length(p - u.earTips.zw));
                if (dTip < 12.0f) {
                    rVal = mix(rawR, rVal, smoothstep_fast(4.0f, 12.0f, dTip));
                }
            }
            tileC[ty][tx] = sminPoly(rVal, tailG, 5.0f);
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // 4. 全部 barrier 已结束，越界线程可安全退出
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    float rTop = tileC[ly    ][lx] + 2.0f * tileC[ly    ][lx + 1] + tileC[ly    ][lx + 2];
    float rMid = tileC[ly + 1][lx] + 2.0f * tileC[ly + 1][lx + 1] + tileC[ly + 1][lx + 2];
    float rBot = tileC[ly + 2][lx] + 2.0f * tileC[ly + 2][lx + 1] + tileC[ly + 2][lx + 2];
    float finalD = (rTop + 2.0f * rMid + rBot) * 0.0625f;
    float shadowCov = tileShadow[ly][lx];
    outTex.write(float4(finalD, shadowCov, 0.0f, 0.0f), gid);
}

// MARK: - Render Pass: 紧致 AABB Quad 合成（裁掉 70%~85% 空白片元，VS 插值 sdfUV）

struct QuadOut {
    float4 pos [[position]];
    float2 sdfUV;
};

inline QuadOut makeTightQuad(uint vid, float4 logicBox, constant SDFUniforms &u) {
    float minX = max(logicBox.x, u.viewScale.z - u.viewScale.x);
    float maxX = min(logicBox.z, u.viewScale.z + u.viewScale.x);
    float minY = max(logicBox.y, u.viewScale.w - u.viewScale.y);
    float maxY = min(logicBox.w, u.viewScale.w + u.viewScale.y);
    if (minX >= maxX || minY >= maxY) {
        QuadOut empty;
        empty.pos = float4(2.0f, 2.0f, 0.0f, 1.0f);
        empty.sdfUV = float2(-1.0f);
        return empty;
    }

    // triangleStrip 四角：0=(minX,minY), 1=(maxX,minY), 2=(minX,maxY), 3=(maxX,maxY)
    float lx = (vid & 1u) ? maxX : minX;
    float ly = (vid & 2u) ? maxY : minY;

    float2 ndc;
    ndc.x = (lx - u.viewScale.z) / u.viewScale.x;
    ndc.y = -(ly - u.viewScale.w) / u.viewScale.y;

    float2 gridSize = float2(u.counts.zw) * u.gridBounds.z;
    QuadOut o;
    o.pos = float4(ndc, 0.0f, 1.0f);
    o.sdfUV = (float2(lx, ly) - u.gridBounds.xy) / gridSize;
    return o;
}

vertex QuadOut cat_shadow_vs(uint vid [[vertex_id]], constant SDFUniforms &u [[buffer(0)]]) {
    float sinE = max(0.1f, u.shadowOrigin.w);
    float padBody = u.blendParams.z + 5.0f;
    float4 bodyBox = float4(
        u.totalBounds.x - padBody, u.totalBounds.y - padBody,
        u.totalBounds.z + padBody, u.totalBounds.w + padBody
    );
    float4 shBox = float4(
        u.shadowBounds.x - 6.5f, u.shadowBounds.y * sinE - 6.5f,
        u.shadowBounds.z + 6.5f, u.shadowBounds.w * sinE + 6.5f
    );
    float4 box = float4(
        min(bodyBox.x, shBox.x), min(bodyBox.y, shBox.y),
        max(bodyBox.z, shBox.z), max(bodyBox.w, shBox.w)
    );
    return makeTightQuad(vid, box, u);
}

vertex QuadOut cat_body_vs(uint vid [[vertex_id]], constant SDFUniforms &u [[buffer(0)]]) {
    float padBody = u.blendParams.z + 4.0f;
    float4 bodyBox = float4(
        u.totalBounds.x - padBody, u.totalBounds.y - padBody,
        u.totalBounds.z + padBody, u.totalBounds.w + padBody
    );
    return makeTightQuad(vid, bodyBox, u);
}

// 1) 柔和地面投影 + 微弱外晕（rg16Float: r=finalD, g=shadowCov）
fragment float4 cat_shadow_fs(
    QuadOut in [[stage_in]],
    constant SDFUniforms &u [[buffer(0)]],
    texture2d<float, access::sample> sdfTex [[texture(0)]]
) {
    float2 uv = in.sdfUV;
    if (uv.x < 0.0f || uv.x > 1.0f || uv.y < 0.0f || uv.y > 1.0f) discard_fragment();
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 sampleVal = sdfTex.sample(s, uv).rg;
    float d = sampleVal.r;
    float outlineW = u.blendParams.z;
    float shAlpha = clamp(sampleVal.g * u.blendParams.w, 0.0f, 1.0f);
    float halo = 0.09f * smoothstep_fast(outlineW + 3.5f, outlineW, d);
    float a = max(shAlpha, halo);
    if (a <= 0.002f) discard_fragment();
    return float4(0.0f, 0.0f, 0.0f, a);
}

// 2) 纯白贴纸外描边 + 猫本体毛色（预乘 Alpha 混合于 backFX 之上）
fragment float4 cat_body_fs(
    QuadOut in [[stage_in]],
    constant SDFUniforms &u [[buffer(0)]],
    texture2d<float, access::sample> sdfTex [[texture(0)]]
) {
    float2 uv = in.sdfUV;
    if (uv.x < 0.0f || uv.x > 1.0f || uv.y < 0.0f || uv.y > 1.0f) discard_fragment();
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float d = sdfTex.sample(s, uv).r;
    float aa = max(0.08f, fwidth(d) * 0.75f);
    float outlineW = u.blendParams.z;

    float rim = 1.0f - smoothstep_fast(outlineW - aa, outlineW + aa, d);
    if (rim <= 0.001f) discard_fragment();
    float inside = 1.0f - smoothstep_fast(-aa, aa, d);

    float3 rgb = mix(u.colorsSticker.rgb, u.colorsFur.rgb, inside);
    return float4(rgb * rim, rim);
}

// 3) 内轮廓边叠加（先采样 r8Unorm rimTex，早退 discard_fragment 免读 sdfTex）
fragment float4 cat_rim_fs(
    QuadOut in [[stage_in]],
    constant SDFUniforms &u [[buffer(0)]],
    texture2d<float, access::sample> sdfTex [[texture(0)]],
    texture2d<float, access::sample> rimTex [[texture(1)]]
) {
    float2 uv = in.sdfUV;
    if (uv.x < 0.0f || uv.x > 1.0f || uv.y < 0.0f || uv.y > 1.0f) discard_fragment();
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float r = rimTex.sample(s, uv).r;
    if (r <= 0.01f) discard_fragment();
    float d = sdfTex.sample(s, uv).r;
    if (d >= 0.0f) discard_fragment();

    float a = clamp(r * 0.85f, 0.0f, 1.0f) * (1.0f - smoothstep_fast(-0.4f, 0.1f, d));
    return float4(u.colorsRim.rgb * a, a);
}
