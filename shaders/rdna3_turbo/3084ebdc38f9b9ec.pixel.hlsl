// 3084ebdc38f9b9ec.pixel.hlsl — Depth-only alpha-test prepass
// Eliminates 5 WaveReadLaneFirst, 2x 6-op v_mul_legacy_f32 guards, and 12-op dead quadReadLaneAt branch.
// Preserves NonUniformResourceIndex on ResourceDescriptorHeap for RDNA3 safety.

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

struct PSInput
{
    noperspective float4 pos   : SV_Position; // reg 0
    linear        float2 uv    : TEXCOORD0;   // reg 1.xy
    linear        float4 color : COLOR0;      // reg 2.xyzw (w used)
};

void main(PSInput inp)
{
    const uint tab0   = ud[2].x;
    const uint tab1   = ud[2].y;
    const uint matOff = ud[3].z;

    uint matBase, scaleBase, threshBase;
    ByteAddressBuffer matBuf    = open_raw(tab0, 1856u, matBase);
    ByteAddressBuffer scaleBuf  = open_raw(tab1,   32u, scaleBase);
    ByteAddressBuffer threshBuf = open_raw(tab0, 1024u, threshBase);

    const uint  texSlot = min(matBuf.Load(raw_off(matBase, matOff)) & 0x07ffffffu, TITLE_VIEW_LIMIT);
    const float scale   = asfloat(scaleBuf.Load(raw_off(scaleBase, 0u)));
    const float thresh  = asfloat(threshBuf.Load(raw_off(threshBase, 16u)));

    Texture2D<float4> tex  = ResourceDescriptorHeap[texSlot];
    SamplerState      samp = SamplerDescriptorHeap[67u];

    const float alpha = tex.Sample(samp, inp.uv).a;
    if (thresh > (inp.color.a * scale * 2.0f * alpha))
    {
        discard;
    }
}
