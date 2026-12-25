#include <metal_stdlib>
using namespace metal;

// 严格对齐 Sources/Common/MathTypes.swift

struct EllipsoidGPU {
    float4 centerDepthY; // cx, cy, depth, worldY
    float4 cov;          // m00, m01, m11, radiusEst
    float4 invCov;       // inv00, inv01, inv11, dz2
    float4 depthGrad;    // gradX, gradY, partId, maxBoundSq
    float4 shadowPosCov; // shX, shZ, sh00, sh01
    float4 shadowExtra;  // sh11, shadowMinR, sInv00, sInv01
};

struct SegmentGPU {
    int4 meta;     // idxA, idxB, partId, rimKind
    float4 params; // blendK, insetG, pad0, pad1
    float4 bounds; // minX, minY, maxX, maxY
};

struct SDFUniforms {
    float4 gridBounds;    // minX, minY, cellSize, invCellSize
    int4 counts;          // ellipsoidCount, segmentCount, gridW, gridH
    float4 blendParams;   // legBlendA, earMelt, outlineW, shadowAlpha
    float4 earTips;       // earLTipX, earLTipY, earRTipX, earRTipY
    float4 shadowOrigin;  // rootX, rootZ, shadowScale, sinElev
    float4 colorsFur;
    float4 colorsRim;
    float4 colorsSticker;
    float4 viewScale;     // viewHalfW, viewHalfH, centerOffsetX, centerOffsetY
    float4 drawFlags;     // renderScale, rimWidthLogic, showRim, reserved
    float4 totalBounds;   // minX, minY, maxX, maxY（整猫线段并集包围盒）
    float4 shadowBounds;  // minX, minY, maxX, maxY（地面投影 pG 空间包围盒）
};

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

// 预计算 24 方向单位向量，彻底消除 GPU 逐像素 sin/cos 开销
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

/// 3D 表面最大深度查询（用于内轮廓边缘判定）
inline float queryDepth(float2 p, constant EllipsoidGPU *ellipsoids, int count, int skipMask) {
    float best = -1e9f;
    for (int i = 0; i < count; ++i) {
        EllipsoidGPU e = ellipsoids[i];
        int part = int(e.depthGrad.z + 0.5f);
        if ((skipMask >> part) & 1) continue;
        float dx = p.x - e.centerDepthY.x;
        float dy = p.y - e.centerDepthY.y;
        if (dx * dx + dy * dy > e.depthGrad.w) continue;
        float a = 1.0f - (dx * dx * e.invCov.x + 2.0f * dx * dy * e.invCov.y + dy * dy * e.invCov.z);
        if (a <= 0.0f) continue;
        float d = e.centerDepthY.z + e.depthGrad.x * dx + e.depthGrad.y * dy + sqrt(a * e.invCov.w);
        best = max(best, d);
    }
    return best;
}

// MARK: - Compute Pass 1: 9 部位 SDF 构建 + 柔和地面投影 + 内轮廓边掩码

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

        // 与 app.js `Aq()` 相同的部位平滑合并顺序
        float dBody = partD[0];
        float dE = sminPoly(dBody, partD[6], 4.0f);
        float legBlend = u.blendParams.x;
        for (int leg = 1; leg <= 4; ++leg) {
            dE = min(dE, sminPoly(dBody, partD[leg], legBlend));
        }
        float headEar = sminPoly(partD[6], min(partD[7], partD[8]), u.blendParams.y);
        mergedNoTail = min(dE, headEar);
        tailD = partD[5];

        // 内轮廓边缘遮挡判定（还原黑猫 #414141 与橘猫 #B4520F 的清晰立体分界线）
        float rimW = max(1.35f, u.drawFlags.y * 1.45f);
        if (mergedNoTail < 0.0f && u.drawFlags.z > 0.5f) {
            float eLTipDist = length(p - u.earTips.xy);
            float eRTipDist = length(p - u.earTips.zw);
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
                    float k = smoothstep_fast(eLo, eHi, selfD - behindD) * smoothstep_fast(0.0f, 1.8f, -mergedNoTail);
                    if (pt == 7) k *= (1.0f - smoothstep_fast(7.0f, 15.0f, eLTipDist));
                    if (pt == 8) k *= (1.0f - smoothstep_fast(7.0f, 15.0f, eRTipDist));
                    float edgeFade = smoothstep_fast(rimW + 0.4f, 0.2f, -pd);
                    rimMask = max(rimMask, k * edgeFade);
                }
            }
        }
    }

    // 地面投影透明度估算（pG 空间 AABB 早退 + 间隔采样提升 GPU 性能）
    float sinE = max(0.1f, u.shadowOrigin.w);
    float2 pG = float2(p.x, p.y / sinE);
    float shadowCov = 0.0f;
    bool inShadowBox = (pG.x >= u.shadowBounds.x && pG.x <= u.shadowBounds.z &&
                        pG.y >= u.shadowBounds.y && pG.y <= u.shadowBounds.w);
    if (inShadowBox) {
        float shScale = u.shadowOrigin.z;
        float2 rootXZ = u.shadowOrigin.xy;
        float minShadowD = 1e9f;
        for (int i = 0; i < elCount; i += 2) {
            EllipsoidGPU e = ellipsoids[i];
            float2 c = rootXZ + (e.shadowPosCov.xy - rootXZ) * shScale;
            float2 dp = pG - c;
            if (dot(dp, dp) > 3600.0f) continue;
            float s00 = e.shadowPosCov.z * shScale * shScale;
            float s01 = e.shadowPosCov.w * shScale * shScale;
            float s11 = e.shadowExtra.x * shScale * shScale;
            float spread = 0.55f + max(0.0f, e.centerDepthY.w) / 38.0f;
            float det = s00 * s11 - s01 * s01;
            if (det <= 1e-4f) continue;
            float qVal = (dp.x * dp.x * s11 - 2.0f * dp.x * dp.y * s01 + dp.y * dp.y * s00) / det;
            float rApprox = sqrt(max(1.0f, (s00 + s11) * 0.5f));
            float dSh = (sqrt(max(0.0f, qVal)) - 1.0f) * rApprox / max(0.35f, spread);
            minShadowD = min(minShadowD, dSh);
        }
        // 等效原网页 8 层 [-4.5..+4.5] 渐进叠加半影
        shadowCov = smoothstep_fast(5.8f, -4.5f, minShadowD);
    }

    outA.write(float4(mergedNoTail, tailD, shadowCov, mergedNoTail), gid);
    outRim.write(float4(rimMask, 0.0f, 0.0f, 0.0f), gid);
}

// MARK: - Compute Pass 2: threadgroup 共享内存合并 3×3 平滑卷积（等价 [1,2,1]⊗[1,2,1]/16，仅平滑 R 通道）

kernel void sdf_blur_3x3(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant SDFUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 lid [[thread_position_in_threadgroup]],
    uint2 tgid [[threadgroup_position_in_grid]]
) {
    int w = u.counts.z, h = u.counts.w;
    threadgroup float tile[18][18];

    int baseX = int(tgid.x) * 16 - 1;
    int baseY = int(tgid.y) * 16 - 1;
    int lx = int(lid.x);
    int ly = int(lid.y);

    // 全部 16×16 线程协作填充 18×18 共享内存（包含 1px 边界 halo 与 4 个角点）
    for (int ty = ly; ty < 18; ty += 16) {
        int sy = clamp(baseY + ty, 0, h - 1);
        for (int tx = lx; tx < 18; tx += 16) {
            int sx = clamp(baseX + tx, 0, w - 1);
            tile[ty][tx] = inTex.read(uint2(sx, sy)).r;
        }
    }

    // 禁止在 barrier 之前对越界线程提前 return
    threadgroup_barrier(mem_flags::mem_threadgroup);

    if (int(gid.x) >= w || int(gid.y) >= h) return;

    float4 c = inTex.read(gid);
    float rTop = tile[ly    ][lx] + 2.0f * tile[ly    ][lx + 1] + tile[ly    ][lx + 2];
    float rMid = tile[ly + 1][lx] + 2.0f * tile[ly + 1][lx + 1] + tile[ly + 1][lx + 2];
    float rBot = tile[ly + 2][lx] + 2.0f * tile[ly + 2][lx + 1] + tile[ly + 2][lx + 2];
    c.r = (rTop + 2.0f * rMid + rBot) * 0.0625f;
    outTex.write(c, gid);
}

// MARK: - Compute Pass 3: 耳尖锐利度恢复 + 尾巴平滑并集

kernel void sdf_merge_tail(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant SDFUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    int w = u.counts.z, h = u.counts.w;
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    float4 c = inTex.read(gid);
    float2 p = u.gridBounds.xy + (float2(gid) + 0.5f) * u.gridBounds.z;
    float dL = length(p - u.earTips.xy);
    float dR = length(p - u.earTips.zw);
    float dTip = min(dL, dR);
    float rVal = c.r;
    if (dTip < 12.0f) {
        rVal = mix(c.a, rVal, smoothstep_fast(4.0f, 12.0f, dTip));
    }
    rVal = sminPoly(rVal, c.g, 5.0f);
    c.r = rVal;
    outTex.write(c, gid);
}

// MARK: - Render Pass: 全屏紧致窗口解析合成

struct QuadOut {
    float4 pos [[position]];
    float2 logicPos;
};

vertex QuadOut cat_composite_vs(uint vid [[vertex_id]], constant SDFUniforms &u [[buffer(0)]]) {
    float2 corners[3] = {
        float2(-1.0f, -1.0f),
        float2( 3.0f, -1.0f),
        float2(-1.0f,  3.0f)
    };
    float2 ndc = corners[vid];
    QuadOut o;
    o.pos = float4(ndc, 0.0f, 1.0f);
    // ndc.y = +1 -> 屏幕顶部（逻辑 Y 负方向）
    o.logicPos = float2(
        ndc.x * u.viewScale.x + u.viewScale.z,
        -ndc.y * u.viewScale.y + u.viewScale.w
    );
    return o;
}

// 1) 仅输出柔和地面投影 + 微弱外晕（供 backFX 夹在阴影与贴纸本体之间）
fragment float4 cat_shadow_fs(
    QuadOut in [[stage_in]],
    constant SDFUniforms &u [[buffer(0)]],
    texture2d<float, access::sample> sdfTex [[texture(0)]]
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 gridSize = float2(u.counts.zw) * u.gridBounds.z;
    float2 uv = (in.logicPos - u.gridBounds.xy) / gridSize;
    bool inBounds = (uv.x >= 0.0f && uv.x <= 1.0f && uv.y >= 0.0f && uv.y <= 1.0f);
    float4 sampleVal = inBounds ? sdfTex.sample(s, uv) : float4(SDF_MAX_DIST, SDF_MAX_DIST, 0.0f, SDF_MAX_DIST);

    float d = sampleVal.r;
    float outlineW = u.blendParams.z;
    float shAlpha = clamp(sampleVal.b * u.blendParams.w, 0.0f, 1.0f);
    float halo = 0.09f * smoothstep_fast(outlineW + 3.5f, outlineW, d);
    return float4(0.0f, 0.0f, 0.0f, max(shAlpha, halo));
}

// 2) 输出纯白贴纸外描边 + 猫本体毛色（预乘 Alpha 混合于 backFX 之上）
fragment float4 cat_body_fs(
    QuadOut in [[stage_in]],
    constant SDFUniforms &u [[buffer(0)]],
    texture2d<float, access::sample> sdfTex [[texture(0)]]
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 gridSize = float2(u.counts.zw) * u.gridBounds.z;
    float2 uv = (in.logicPos - u.gridBounds.xy) / gridSize;
    if (uv.x < 0.0f || uv.x > 1.0f || uv.y < 0.0f || uv.y > 1.0f) return float4(0.0f);

    float d = sdfTex.sample(s, uv).r;
    float aa = max(0.08f, fwidth(d) * 0.75f);
    float outlineW = u.blendParams.z;

    float rim = 1.0f - smoothstep_fast(outlineW - aa, outlineW + aa, d);
    float inside = 1.0f - smoothstep_fast(-aa, aa, d);
    if (rim <= 0.001f) return float4(0.0f);

    float3 rgb = mix(u.colorsSticker.rgb, u.colorsFur.rgb, inside);
    return float4(rgb * rim, rim);
}

// 内轮廓边叠加（置于条纹与五官绘制之后，对齐原网页层次）
fragment float4 cat_rim_fs(
    QuadOut in [[stage_in]],
    constant SDFUniforms &u [[buffer(0)]],
    texture2d<float, access::sample> sdfTex [[texture(0)]],
    texture2d<float, access::sample> rimTex [[texture(1)]]
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 gridSize = float2(u.counts.zw) * u.gridBounds.z;
    float2 uv = (in.logicPos - u.gridBounds.xy) / gridSize;
    if (uv.x < 0.0f || uv.x > 1.0f || uv.y < 0.0f || uv.y > 1.0f) return float4(0.0f);

    float d = sdfTex.sample(s, uv).r;
    float r = rimTex.sample(s, uv).r;
    if (d >= 0.0f || r <= 0.01f) return float4(0.0f);

    float a = clamp(r * 0.85f, 0.0f, 1.0f) * (1.0f - smoothstep_fast(-0.4f, 0.1f, d));
    return float4(u.colorsRim.rgb * a, a);
}
