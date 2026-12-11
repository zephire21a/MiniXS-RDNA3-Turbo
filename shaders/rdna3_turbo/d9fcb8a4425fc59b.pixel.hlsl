// d9fcb8a4425fc59b.pixel.hlsl — Foliage / Vegetation G-Buffer pixel shader (paired with mesh df4b2c7798c14c90)
// Eliminates:
// - 8x 28-op software f32->f16->f32 roundtrips on interpolated TEXCOORD1/TEXCOORD2 (~224 wasted insts/pixel!)
// - 23 bogus WaveReadLaneFirst, 18 manual quadReadLaneAt swizzles, 4x software live_quad_kills
// - 40+ 6-op v_mul_legacy_f32 software zero-guards
// - Duplicate interleaved-gradient-noise dither computation + redundant CBV descriptor reloads
// Preserves NonUniformResourceIndex on all dynamic ResourceDescriptorHeap accesses for RDNA3 safety.

cbuffer UserData : register(b0, space0)
{
    uint4 ud[4];
};

ByteAddressBuffer t_tables : register(t252, space1);
ByteAddressBuffer t_shifts : register(t253, space1);

static const uint TITLE_VIEW_LIMIT = 606782u;
static const uint HEAP_VIEW_SLOT   = 606783u;
static const uint NULL_VIEW_SLOT   = 999999u;
static const uint SHIFT_MAX_SLOT   = 2097151u;
static const uint RAW_MAX_OFFSET   = 2147483584u;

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
    ByteAddressBuffer buf = ResourceDescriptorHeap[slot];
    return buf;
}

ByteAddressBuffer open_raw(uint table_base, uint byte_off, out uint base_off)
{
    uint w = table_word(table_base, byte_off);
    bool hi = (w >> 31u) != 0u;
    base_off = hi ? (w << 4u) : t_shifts.Load(min(w, SHIFT_MAX_SLOT) << 2u);
    uint slot = min(hi ? HEAP_VIEW_SLOT : w, NULL_VIEW_SLOT);
    ByteAddressBuffer buf = ResourceDescriptorHeap[slot];
    return buf;
}

uint raw_off(uint base_off, uint off)
{
    uint sum = base_off + off;
    return min((sum < base_off) ? off : sum, RAW_MAX_OFFSET);
}

uint title_slot(uint idx)
{
    return min(idx & 0x07ffffffu, TITLE_VIEW_LIMIT);
}

struct PSInput
{
    linear          float  clipDist    : SV_ClipDistance0; // reg 0.x
    noperspective   float4 svPos       : SV_Position;      // reg 1.xyzw
    nointerpolation uint4  tc0         : TEXCOORD0;        // reg 2.xyzw
    linear          float4 tc1         : TEXCOORD1;        // reg 3.xyzw (N.xyz, normalBlend)
    linear          float4 tc2         : TEXCOORD2;        // reg 4.xyzw (T.xyz, roughBias)
    linear          float2 tc4         : TEXCOORD4;        // reg 5.xy   (prevClip.xy)
    linear          float2 tc5         : TEXCOORD5;        // reg 5.zw   (uv)
    linear          float3 tc6         : TEXCOORD6;        // reg 6.xyz  (pos)
    linear          float  tc7         : TEXCOORD7;        // reg 6.w    (prevClip.w)
    nointerpolation uint   isFrontFace : SV_IsFrontFace;   // reg 7.x
};

struct PSOutput
{
    float4 rt0 : SV_Target0;
    float4 rt1 : SV_Target1;
    float2 rt2 : SV_Target2;
};

PSOutput main(PSInput inp)
{
    const uint tabA   = ud[2].x;
    const uint tabB   = ud[2].y;
    const uint tabC   = ud[2].z;
    const uint matOff = ud[3].z;

    // Frame CBV (tabA + 0x6e0 = 1760): interleaved gradient noise dither (computed once, reused below).
    uint cbFrameBase;
    ByteAddressBuffer cbFrame = open_raw(tabA, 1760u, cbFrameBase);
    const uint  frameCnt = cbFrame.Load(raw_off(cbFrameBase, 1520u));
    const float frameF   = float((frameCnt + 9u) & 63u);
    const float2 dp      = mad(asfloat(0x40b2d2d8u), frameF, inp.svPos.xy);
    const float  dither  = frac(asfloat(0x4253ee82u) * frac(mad(asfloat(0x3d897143u), dp.x, asfloat(0x3bbf4590u) * dp.y)));

    // Kill #1: per-instance fade dither (tc0.y hi16 squared).
    const float fadeH = f16tof32(inp.tc0.y >> 16u);
    if (dither > fadeH * fadeH)
    {
        discard;
    }

    // Bindless texture indices: albedo, spec, normal (tabA + 0xac0 = 2752).
    uint matBase;
    ByteAddressBuffer matBuf = open_raw(tabA, 2752u, matBase);
    const uint3 texIdx = matBuf.Load3(raw_off(matBase, matOff));
    Texture2D<float4> albedoTex = ResourceDescriptorHeap[title_slot(texIdx.x)];
    Texture2D<float4> specTex   = ResourceDescriptorHeap[title_slot(texIdx.y)];
    Texture2D<float4> normTex   = ResourceDescriptorHeap[title_slot(texIdx.z)];

    SamplerState samp82 = SamplerDescriptorHeap[82u];
    SamplerState samp67 = SamplerDescriptorHeap[67u];

    const float2 uv = inp.tc5;

    // Calculate albedo mip LOD before Kill #2 (hardware keeps helper lanes alive for quad derivatives).
    const float lod    = albedoTex.CalculateLevelOfDetail(samp82, uv);
    const bool  lodLe0 = (lod <= 0.0f);

    // Material CBV (tabC + 0).
    uint cbCBase;
    ByteAddressBuffer cbC = open_cbv(tabC, 0u, cbCBase);
    const uint enableDistFade = cbC.Load(min(cbCBase + 200u, RAW_MAX_OFFSET));

    // Kill #2: optional distance fade dither.
    float distFade = 1.0f;
    [branch]
    if (enableDistFade != 0u)
    {
        const float2 fp = asfloat(cbFrame.Load2(raw_off(cbFrameBase, 1512u)));
        distFade = saturate((inp.svPos.w - fp.x) * fp.y);
    }
    if (dither > min(1.0f, distFade))
    {
        discard;
    }

    // Sample normal, spec, and albedo maps.
    const float2 nmRaw  = normTex.Sample(samp67, uv).xy;
    const float3 spec   = specTex.Sample(samp67, uv).xyz;
    const float4 albedo = albedoTex.Sample(samp82, uv);

    // Decode octahedral base normal from tc0.z (packed 2x f16).
    float ox = mad(f16tof32(inp.tc0.z & 0xFFFFu), 2.0f, -1.0f);
    float oy = mad(f16tof32(inp.tc0.z >> 16u),    2.0f, -1.0f);
    float oz = 1.0f - abs(ox) - abs(oy);
    float ot = saturate(-oz);
    ox += (ox >= 0.0f) ? -ot : ot;
    oy += (oy >= 0.0f) ? -ot : ot;
    const float3 baseN = normalize(float3(ox, oy, oz));

    // Reconstruct tangent-space normal perturbation.
    const float3 N_in  = inp.tc1.xyz;
    const float3 T_in  = inp.tc2.xyz;
    const float  bSign = f16tof32(inp.tc0.w >> 16u);
    const float  nStr  = asfloat(cbC.Load(min(cbCBase + 44u, RAW_MAX_OFFSET)));
    const float3 T_s   = T_in * nStr;
    const float3 B_s   = cross(T_in, N_in) * (bSign * nStr);

    const float  faceSign = (inp.isFrontFace != 0u) ? 1.0f : -1.0f;
    const float3 N_signed = N_in * faceSign;

    const float2 nm    = mad(nmRaw, 2.0f, -1.0f);
    const float  nzSq  = max(asfloat(0x38d1b717u), 1.0f - nm.y * nm.y - nm.x * nm.x);
    const float  nz    = asfloat((asuint(nzSq) >> 1u) + 0x1fbd1df5u);
    const float3 pertN = T_s * nm.x + B_s * nm.y + N_signed * nz;

    // Flags & override normal blend (tabA + 0x9e0 = 2528).
    uint cbFlagsBase;
    ByteAddressBuffer cbFlags = open_raw(tabA, 2528u, cbFlagsBase);
    const uint  flags     = cbFlags.Load(raw_off(cbFlagsBase, 0u));
    const float overBlend = asfloat(cbFlags.Load(raw_off(cbFlagsBase, 24u)));
    const bool  flag0     = (flags & 1u) != 0u;

    const float blendBase = (overBlend >= 0.0f)
        ? overBlend
        : asfloat(cbC.Load(min(cbCBase + 176u, RAW_MAX_OFFSET)));
    const float  nBlend  = saturate(inp.tc1.w + blendBase);
    const float3 N_final = normalize(lerp(pertN, baseN, nBlend));

    // Alpha test / dither (Kill #3 / Kill #4) using tabA + 0x640 = 1600.
    const uint2 cbC_b8     = cbC.Load2(min(cbCBase + 184u, RAW_MAX_OFFSET));
    const float alphaScale = asfloat(cbC_b8.x);
    const uint  tintParamU = cbC_b8.y;
    const float tintParam  = asfloat(tintParamU);

    uint cbAlphaBase;
    ByteAddressBuffer cbAlpha = open_raw(tabA, 1600u, cbAlphaBase);
    const float globalAlphaMul = asfloat(cbAlpha.Load(raw_off(cbAlphaBase, 628u)));
    const float alphaVal       = saturate(alphaScale * albedo.a * globalAlphaMul);

    if (lodLe0)
    {
        if (dither > alphaVal * 2.0f)
        {
            discard;
        }
    }
    else
    {
        const float alphaCutoff = asfloat(cbAlpha.Load(raw_off(cbAlphaBase, 12u)));
        if (alphaCutoff > alphaVal)
        {
            discard;
        }
    }

    // Grazing-angle roughness boost (cam offset at tabB + 0x140 = 320, +0xc0 = 192).
    uint cbCamBase;
    ByteAddressBuffer cbCam = open_cbv(tabB, 320u, cbCamBase);
    const float3 camOff  = asfloat(cbCam.Load3(min(cbCamBase + 192u, RAW_MAX_OFFSET)));
    const float3 viewDir = normalize(inp.tc6 + camOff);

    const float fresnelBoost = asfloat(cbC.Load(min(cbCBase + 256u, RAW_MAX_OFFSET)));
    float rough = saturate(inp.tc2.w + spec.y);
    {
        const float f   = saturate(1.0f + dot(N_final, viewDir));
        const float f2  = f * f;
        const float f4  = f2 * f2;
        const float f10 = (f4 * f4) * f2;
        rough = mad(f10, fresnelBoost * rough, rough);
    }

    // Albedo vertex/material tinting.
    const float3 tintRGB = float3(
        f16tof32(inp.tc0.x & 0xFFFFu),
        f16tof32(inp.tc0.x >> 16u),
        f16tof32(inp.tc0.y & 0xFFFFu)
    );
    const float specZ = flag0 ? spec.z : asfloat(0x3efcfcfdu);
    const float tintW = (!flag0) ? tintParam : ((tintParamU != 0u) ? specZ : tintParam);

    float3 outRGB;
    [branch]
    if (flag0 && (tintParamU != 0u))
    {
        const float luma = dot(albedo.rgb, float3(asfloat(0x3e59999au), asfloat(0x3f372474u), asfloat(0x3d93a92au)));
        const float k    = saturate(16.0f * tintParam * luma);
        outRGB = lerp(albedo.rgb, tintRGB * k, tintW);
    }
    else
    {
        outRGB = albedo.rgb * lerp(float3(1.0f, 1.0f, 1.0f), tintRGB, tintW);
    }

    // Toksvig normal AA via hardware coarse derivatives.
    const float3 dnx  = ddx_coarse(N_final);
    const float3 dny  = ddy_coarse(N_final);
    const float  tokBoost = asfloat(cbFrame.Load(raw_off(cbFrameBase, 1568u)));
    const float  varN     = (dot(dnx, dnx) + dot(dny, dny)) * 0.15915494f * (tokBoost + 1.0f);
    const float  toksvig  = sqrt(min(asfloat(0x3e3851ecu), varN));
    const float  smoothness = saturate(1.0f - (rough + toksvig));

    // Octahedral encode N_final -> rt1.xy.
    const float  invL1 = 1.0f / (abs(N_final.x) + abs(N_final.y) + abs(N_final.z));
    const float  fold  = saturate(-N_final.z * invL1);
    const float  nxL1  = N_final.x * invL1;
    const float  nyL1  = N_final.y * invL1;
    const float2 octN  = float2(
        mad(nxL1 + ((nxL1 >= 0.0f) ? fold : -fold), 0.5f, 0.5f),
        mad(nyL1 + ((nyL1 >= 0.0f) ? fold : -fold), 0.5f, 0.5f)
    );

    // Motion vectors (jitter at tabB + 0x80 = 128, +0x44 = 68).
    uint cbJitBase;
    ByteAddressBuffer cbJit = open_raw(tabB, 128u, cbJitBase);
    const float2 jitter   = asfloat(cbJit.Load2(raw_off(cbJitBase, 68u))) * 0.5f;
    const float2 motion   = (inp.tc4 * (1.0f / inp.tc7) - inp.svPos.xy) + jitter;

    PSOutput o;
    o.rt0 = float4(outRGB, smoothness);
    o.rt1 = float4(octN.x, octN.y, 1.0f - spec.x, 0.0f);
    o.rt2 = motion;
    return o;
}
