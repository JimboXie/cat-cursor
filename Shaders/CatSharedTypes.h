#ifndef CAT_SHARED_TYPES_H
#define CAT_SHARED_TYPES_H

// 严格对齐 Sources/Common/MathTypes.swift（离线预编译与运行时回退拼接共用单一定义）

struct EllipsoidGPU {
    float4 centerDepthY; // cx, cy, depth, worldY
    float4 cov;          // m00, m01, m11, reserved
    float4 invCov;       // inv00, inv01, inv11, dz2
    float4 depthGrad;    // gradX, gradY, partId, maxBoundSq
    float4 shadowPosCov; // scx, scz, sInv00, sInv01
    float4 shadowExtra;  // sInv11, rOverSpread, shadowMaxSq, 0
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
    float4 drawFlags;     // renderScale, rimWidthLogic, showRim, sharpEar
    float4 totalBounds;   // minX, minY, maxX, maxY（整猫线段并集包围盒）
    float4 shadowBounds;  // minX, minY, maxX, maxY（地面投影 pG 空间包围盒）
};

struct VectorVertex {
    float2 pos;    // 逻辑坐标 (x, y)（Y 向下）
    uchar4 color;  // RGBA 8-bit 归一化（Swift 小端序 UInt32: r | g<<8 | b<<16 | a<<24）
    uint flags;    // bit 0 = clipToBody
};

#endif
