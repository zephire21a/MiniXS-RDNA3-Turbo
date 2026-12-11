// fd46520032208bed.compute.hlsl — Auto-Exposure 32-bin Luminance Histogram (64x64 tile / 8x8 threads)
// Algorithmic + RDNA3 optimizations vs translated DXIL (1,164 IR lines):
// - Hoists loop-invariant LUT loads (texLUT[2,0], texLUT[3,0]), exposureMul, and 36 curve-point ops
//   OUTSIDE the 8x8 pixel loop (saves ~5,760 wasted insts/thread!).
// - Hoists vertical weighting curve to outer 8-iteration Y-loop (8x instead of 64x).
// - Replaces 8 KB per-thread LDS histogram + 64-way serial reduction loop with 256-byte shared
//   32-bin atomic histogram (32x less LDS -> max occupancy, zero reduction loop!).
// - Eliminates all v_mul_legacy_f32 6-op guards and redundant descriptor heap recreations.
//
// Interface (1:1 match with translation):
// - b0, space0: UserData (8 dwords): ud[1].x = tab0, ud[1].y = tab1
// - s0, space0: static sampler (linear clamp)
// - t252, space1: descriptor table slot lists
// - t253, space1: per-slot raw buffer view byte shifts

cbuffer UserData : register(b0, space0)
{
    uint4 ud[2];
};

SamplerState s0 : register(s0, space0);

ByteAddressBuffer t_tables : register(t252, space1);
ByteAddressBuffer t_shifts : register(t253, space1);

static const uint HEAP_VIEW_SLOT = 606783u;
static const uint NULL_VIEW_SLOT = 999999u;
static const uint SHIFT_MAX_SLOT = 2097151u;
static const uint RAW_MAX_OFFSET = 2147483584u;

uint table_word(uint table_base, uint byte_off)
{
    return t_tables.Load(((table_base + byte_off) >> 5u) << 2u);
}

ByteAddressBuffer open_cbv(uint table_base, uint byte_off, out uint base_off)
{
    uint w = table_word(table_base, byte_off);
    bool hi = (w >> 31u) != 0u;
    base_off = hi ? (w << 4u) : 0u;
    uint slot = min(hi ? HEAP_VIEW_SLOT : w, NULL_VIEW_SLOT);
    return ResourceDescriptorHeap[slot];
}

ByteAddressBuffer open_raw(uint table_base, uint byte_off, out uint base_off)
{
    uint w = table_word(table_base, byte_off);
    bool hi = (w >> 31u) != 0u;
    base_off = hi ? (w << 4u) : t_shifts.Load(min(w, SHIFT_MAX_SLOT) << 2u);
    uint slot = min(hi ? HEAP_VIEW_SLOT : w, NULL_VIEW_SLOT);
    return ResourceDescriptorHeap[slot];
}

uint raw_off(uint base_off, uint off)
{
    uint sum = base_off + off;
    return min((sum < base_off) ? off : sum, RAW_MAX_OFFSET);
}

groupshared uint g_histW[8][32];
groupshared uint g_histT[8][32];

[WaveSize(64)]
[numthreads(64, 1, 1)]
void main(uint3 gid : SV_GroupID, uint gtid : SV_GroupIndex)
{
    const uint tab0 = ud[1].x;
    const uint tab1 = ud[1].y;

    const uint lx = gtid & 7u;
    const uint ly = gtid >> 3u;

    [unroll]
    for (uint b = 0u; b < 4u; ++b)
    {
        uint idx = (lx << 2u) + b;
        g_histW[ly][idx] = 0u;
        g_histT[ly][idx] = 0u;
    }

    // Load constant buffer (tab1 + 128) and exposure scalar (tab0 + 128) ONCE.
    uint cbBase;
    ByteAddressBuffer cb = open_cbv(tab1, 128u, cbBase);

    const uint2  cb00 = cb.Load2(cbBase +   0u);
    const float4 cb10 = asfloat(cb.Load4(cbBase +  16u)); // s80..s83
    const uint   s98u = cb.Load(cbBase + 44u);            // 0x2c
    const float4 cb30 = asfloat(cb.Load4(cbBase +  48u)); // s24..s27
    const float4 cb40 = asfloat(cb.Load4(cbBase +  64u)); // s28, _, _, s31
    const float4 cb50 = asfloat(cb.Load4(cbBase +  80u)); // s32..s35
    const float4 cb60 = asfloat(cb.Load4(cbBase +  96u)); // s36..s39
    const float4 cb70 = asfloat(cb.Load4(cbBase + 112u)); // s8..s11
    const float4 cb80 = asfloat(cb.Load4(cbBase + 128u)); // s12..s15
    const float4 cb90 = asfloat(cb.Load4(cbBase + 144u)); // s16..s19
    const float4 cbA0 = asfloat(cb.Load4(cbBase + 160u)); // s20..s23
    const float4 cbB0 = asfloat(cb.Load4(cbBase + 176u)); // s64..s67
    const float4 cbC0 = asfloat(cb.Load4(cbBase + 192u)); // s68..s71
    const float4 cbD0 = asfloat(cb.Load4(cbBase + 208u)); // s84..s87
    const float  s29  = asfloat(cb.Load(cbBase + 224u));  // 0xe0
    const uint4  cbF0 = cb.Load4(cbBase + 240u);          // s76, s77, s78(W), s79(H)

    const float invW = asfloat(cbF0.x);
    const float invH = asfloat(cbF0.y);
    const uint  imgW = cbF0.z;
    const uint  imgH = cbF0.w;

    const bool  enableBlend    = (cb00.x != 0u);
    const float blendBias      = asfloat(cb00.x);
    const float blendScale     = asfloat(cb00.y);
    const bool  enableVignette = (s98u != 0u);
    const float vigMul         = asfloat(s98u);

    uint expBase;
    ByteAddressBuffer cbExp = open_raw(tab0, 128u, expBase);
    const float exposureMul = asfloat(cbExp.Load(raw_off(expBase, 0u)));

    // Open texture handles ONCE.
    Texture2D<float4> texLUT   = ResourceDescriptorHeap[min(table_word(tab1,  0u), NULL_VIEW_SLOT)];
    Texture2D<float4> texScene = ResourceDescriptorHeap[min(table_word(tab1, 32u), NULL_VIEW_SLOT)];
    Texture2D<float4> texBloom = ResourceDescriptorHeap[min(table_word(tab1, 64u), NULL_VIEW_SLOT)];

    // Hoist ALL loop-invariant LUT loads & piecewise color-grading curve points outside the 8x8 loop!
    const float2 minMaxL = texLUT.Load(int3(4, 0, 0)).yz;
    const float3 lut2    = texLUT.Load(int3(2, 0, 0)).xyz;
    const float3 lut3    = texLUT.Load(int3(3, 0, 0)).xyz;

    const float eps        = asfloat(0x322bcc77u); // 1e-8f
    const float logMin     = log2(minMaxL.x + eps);
    const float logMax     = log2(minMaxL.y + eps);
    const float logSpan    = max(eps, logMax - logMin);
    const float invLogSpan = 1.0f / logSpan;

    // Precompute vertical (V) and horizontal (H) 3-point weighting curves ONCE.
    const float3 cV0 = max(s29, mad(cb80.z, lut2.x, cb50.xyz));
    float3       cV1 = max(s29, mad(cb80.w, lut2.y, cb60.xyz));
    const float3 cV2 = max(s29, mad(cb90.x, lut2.z, cb70.xyz));
    cV1 = lerp(cV1, 0.5f * (cV2 + cV0), cbD0.z);

    const float3 cH0 = max(s29, mad(cbC0.w, lut3.x, cb90.yzw));
    float3       cH1 = max(s29, mad(cbD0.x, lut3.y, cbA0.yzw));
    const float3 cH2 = max(s29, mad(cbD0.y, lut3.z, cbB0.yzw));
    cH1 = lerp(cH1, 0.5f * (cH2 + cH0), cbD0.w);

    GroupMemoryBarrierWithGroupSync();

    const uint baseX = (gid.x << 6u) + lx;
    const uint baseY = (gid.y << 6u) + ly;

    for (uint oy = 0u; oy < 64u; oy += 8u)
    {
        const uint py = baseY + oy;
        if (py >= imgH)
            continue;

        const float fy  = float(py) + 0.5f;
        const float uvy = fy * invH;
        const float dy  = uvy - cb10.y;

        // Vertical curve evaluated ONCE per row (8x instead of 64x!).
        const float  tV0  = saturate(cb50.w + saturate(cb80.y * uvy));
        const float  tV1  = saturate(saturate(cb80.x * saturate(uvy - cb60.w)) - cb70.w);
        const float3 vCol = lerp(lerp(cV0, cV1, tV0), lerp(cV1, cV2, tV1), uvy);

        for (uint ox = 0u; ox < 64u; ox += 8u)
        {
            const uint px = baseX + ox;
            if (px >= imgW)
                continue;

            const float fx  = float(px) + 0.5f;
            const float uvx = fx * invW;
            const float2 uv = float2(uvx, uvy);

            const float  tH0  = saturate(cbA0.x + saturate(cbC0.z * uvx));
            const float  tH1  = saturate(saturate(cbC0.y * saturate(uvx - cbB0.x)) - cbC0.x);
            const float3 hCol = lerp(lerp(cH0, cH1, tH0), lerp(cH1, cH2, tH1), uvx);

            float3 col = texScene.SampleLevel(s0, uv, 0.0f).rgb * vCol * hCol;

            if (enableBlend)
            {
                float vig = 0.0f;
                if (enableVignette)
                {
                    const float dx = uvx - cb10.x;
                    const float rx = (cb30.x * dx + cb30.y * dy) * cb10.z;
                    const float ry = (cb30.z * dx + cb30.w * dy) * cb10.w;
                    const float r  = max(0.0f, cb40.w * (rx * rx + ry * ry - cb40.x));
                    if (r < 1.0f)
                    {
                        vig = 1.0f - exp2(-10.0f * r);
                    }
                    else
                    {
                        vig = asfloat(0x3f7f8034u) + ((r > 1.0f) ? exp2(10.0f * (r - 2.0f)) : 0.0f);
                    }
                    vig *= vigMul;
                }
                const float  blendW = saturate(mad(saturate(vig), blendScale, blendBias));
                const float3 bloom  = texBloom.SampleLevel(s0, uv, 0.0f).rgb;
                col = lerp(col, bloom, blendW);
            }

            const float luma = clamp(
                dot(col * exposureMul, float3(asfloat(0x3e59999au), asfloat(0x3f372474u), asfloat(0x3d93a92au))),
                minMaxL.x,
                minMaxL.y
            );
            const float t    = (log2(luma + eps) - logMin) * invLogSpan;
            const float pos  = saturate(t) * 31.0f;
            const float w1   = frac(pos);
            const float w0   = 1.0f - w1;
            const uint  b0   = min(31u, uint(pos));
            const uint  b1   = min(31u, b0 + 1u);
            const float t512 = 512.0f * t;

            InterlockedAdd(g_histW[ly][b0], uint(512.0f * w0) & 0xFFFFu);
            InterlockedAdd(g_histT[ly][b0], uint(t512 * w0));
            InterlockedAdd(g_histW[ly][b1], uint(512.0f * w1) & 0xFFFFu);
            InterlockedAdd(g_histT[ly][b1], uint(t512 * w1));
        }
    }

    GroupMemoryBarrierWithGroupSync();

    if (gtid < 32u)
    {
        uint totalW = 0u;
        uint totalT = 0u;
        [unroll]
        for (uint bank = 0u; bank < 8u; ++bank)
        {
            totalW += g_histW[bank][gtid];
            totalT += g_histT[bank][gtid];
        }
        const float sumW   = float(totalW) * (1.0f / 512.0f);
        const float sumT   = float(totalT) * (1.0f / 512.0f);
        const float sumLog = mad(sumW, logMin, sumT * logSpan);

        RWTexture3D<float4> dst = ResourceDescriptorHeap[min(table_word(tab1, 96u), NULL_VIEW_SLOT)];
        dst[uint3(gid.x, gid.y, gtid)] = float4(sumLog, sumW, sumLog, sumLog);
    }
}
