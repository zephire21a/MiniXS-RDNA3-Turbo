// f8425d3c03df62a0.compute.hlsl — Neural Face Network FP16 Tiled GEMM (C += A * B)
// Native SM 6.6 RDNA3 FP16 rewrite (-enable-16bit-types):
// - Replaces 11,473-line software-emulated f16 DXIL + 12 bogus globallycoherent UAV stores
// - Uses native float16_t4 outer-product FMA (V_PK_FMA_F16 dual-issue on RDNA3)
// - Padded LDS A_lds[64][17] eliminates all LDS bank conflicts
// - Hoists all 3 RWBuffer<uint4> descriptor heap lookups outside the K-loop
//
// Interface (1:1 match with translation):
// - b0, space0: UserData (8 dwords): ud[1].x = tab0
// - t252, space1: descriptor table slot lists
// - ResourceDescriptorHeap: CBV (tab0+96), RWBuffer<uint4> B(tab0+0), C(tab0+32), A(tab0+64)

cbuffer UserData : register(b0, space0)
{
    uint4 ud[2];
};

ByteAddressBuffer t_tables : register(t252, space1);

static const uint HEAP_VIEW_SLOT = 606783u;
static const uint NULL_VIEW_SLOT = 999999u;
static const uint BUF_MAX_ELEM   = 134217727u;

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

float16_t4 unpack_f16x4(uint4 raw)
{
    return float16_t4(
        asfloat16(uint16_t(raw.x)),
        asfloat16(uint16_t(raw.y)),
        asfloat16(uint16_t(raw.z)),
        asfloat16(uint16_t(raw.w))
    );
}

uint4 pack_f16x4(float16_t4 v)
{
    return uint4(
        uint(asuint16(v.x)),
        uint(asuint16(v.y)),
        uint(asuint16(v.z)),
        uint(asuint16(v.w))
    );
}

groupshared float16_t4 A_lds[64][17];
groupshared float16_t4 B_lds[64][16];

[WaveSize(32)]
[numthreads(16, 16, 1)]
void main(uint3 gid : SV_GroupID, uint3 gtid : SV_GroupThreadID)
{
    const uint tab0 = ud[1].x;
    const uint tx   = gtid.x;
    const uint ty   = gtid.y;

    uint cbBase;
    ByteAddressBuffer cb = open_cbv(tab0, 96u, cbBase);

    const uint4 dims    = cb.Load4(cbBase + 16u);
    const uint  M       = dims.x;
    const uint  K       = dims.y;
    const uint  N       = dims.z;
    const uint  k_slice = dims.w;

    const uint k_start = k_slice << 8u;
    const uint k_end   = min(k_start + 256u, K);

    const uint row0 = (gid.x << 6u) + (ty << 2u);
    const uint col0 = (gid.y << 6u) + (tx << 2u);

    const uint c_off = cb.Load(cbBase + 0u) << 3u;

    float16_t4 acc0 = float16_t4(0.0h, 0.0h, 0.0h, 0.0h);
    float16_t4 acc1 = float16_t4(0.0h, 0.0h, 0.0h, 0.0h);
    float16_t4 acc2 = float16_t4(0.0h, 0.0h, 0.0h, 0.0h);
    float16_t4 acc3 = float16_t4(0.0h, 0.0h, 0.0h, 0.0h);

    if (k_start < k_end)
    {
        const uint2 ab_off = cb.Load2(cbBase + 4u) << 3u;
        const uint  a_off  = ab_off.x;
        const uint  b_off  = ab_off.y;

        RWBuffer<uint4> bufB = ResourceDescriptorHeap[min(table_word(tab0,  0u), NULL_VIEW_SLOT)];
        RWBuffer<uint4> bufA = ResourceDescriptorHeap[min(table_word(tab0, 64u), NULL_VIEW_SLOT)];

        const uint row1 = row0 | 1u;
        const uint row2 = row0 | 2u;
        const uint row3 = row0 | 3u;

        const bool r0_ok = row0 < M;
        const bool r1_ok = row1 < M;
        const bool r2_ok = row2 < M;
        const bool r3_ok = row3 < M;
        const bool n_ok  = col0 < N;

        const uint aBase0 = row0 * K + a_off;
        const uint aBase1 = row1 * K + a_off;
        const uint aBase2 = row2 * K + a_off;
        const uint aBase3 = row3 * K + a_off;
        const uint bColOff = col0 + b_off;

        const uint ldsRow = ty << 2u;

        for (uint k_base = k_start; k_base < k_end; k_base += 64u)
        {
            const uint k_col = k_base + (tx << 2u);
            const bool k_ok  = k_col < K;

            A_lds[ldsRow + 0u][tx] = (r0_ok && k_ok) ? unpack_f16x4(bufA[min((aBase0 + k_col) >> 2u, BUF_MAX_ELEM)]) : float16_t4(0.0h, 0.0h, 0.0h, 0.0h);
            A_lds[ldsRow + 1u][tx] = (r1_ok && k_ok) ? unpack_f16x4(bufA[min((aBase1 + k_col) >> 2u, BUF_MAX_ELEM)]) : float16_t4(0.0h, 0.0h, 0.0h, 0.0h);
            A_lds[ldsRow + 2u][tx] = (r2_ok && k_ok) ? unpack_f16x4(bufA[min((aBase2 + k_col) >> 2u, BUF_MAX_ELEM)]) : float16_t4(0.0h, 0.0h, 0.0h, 0.0h);
            A_lds[ldsRow + 3u][tx] = (r3_ok && k_ok) ? unpack_f16x4(bufA[min((aBase3 + k_col) >> 2u, BUF_MAX_ELEM)]) : float16_t4(0.0h, 0.0h, 0.0h, 0.0h);

            const uint k_row0 = k_base + ldsRow;
            const uint k_row1 = k_row0 | 1u;
            const uint k_row2 = k_row0 | 2u;
            const uint k_row3 = k_row0 | 3u;

            B_lds[ldsRow + 0u][tx] = (k_row0 < K && n_ok) ? unpack_f16x4(bufB[min((k_row0 * N + bColOff) >> 2u, BUF_MAX_ELEM)]) : float16_t4(0.0h, 0.0h, 0.0h, 0.0h);
            B_lds[ldsRow + 1u][tx] = (k_row1 < K && n_ok) ? unpack_f16x4(bufB[min((k_row1 * N + bColOff) >> 2u, BUF_MAX_ELEM)]) : float16_t4(0.0h, 0.0h, 0.0h, 0.0h);
            B_lds[ldsRow + 2u][tx] = (k_row2 < K && n_ok) ? unpack_f16x4(bufB[min((k_row2 * N + bColOff) >> 2u, BUF_MAX_ELEM)]) : float16_t4(0.0h, 0.0h, 0.0h, 0.0h);
            B_lds[ldsRow + 3u][tx] = (k_row3 < K && n_ok) ? unpack_f16x4(bufB[min((k_row3 * N + bColOff) >> 2u, BUF_MAX_ELEM)]) : float16_t4(0.0h, 0.0h, 0.0h, 0.0h);

            GroupMemoryBarrierWithGroupSync();

            [unroll]
            for (uint k4 = 0u; k4 < 16u; ++k4)
            {
                const uint kb = k4 << 2u;
                const float16_t4 b0 = B_lds[kb + 0u][tx];
                const float16_t4 b1 = B_lds[kb + 1u][tx];
                const float16_t4 b2 = B_lds[kb + 2u][tx];
                const float16_t4 b3 = B_lds[kb + 3u][tx];

                const float16_t4 a0 = A_lds[ldsRow + 0u][k4];
                acc0 = mad(a0.xxxx, b0, acc0);
                acc0 = mad(a0.yyyy, b1, acc0);
                acc0 = mad(a0.zzzz, b2, acc0);
                acc0 = mad(a0.wwww, b3, acc0);

                const float16_t4 a1 = A_lds[ldsRow + 1u][k4];
                acc1 = mad(a1.xxxx, b0, acc1);
                acc1 = mad(a1.yyyy, b1, acc1);
                acc1 = mad(a1.zzzz, b2, acc1);
                acc1 = mad(a1.wwww, b3, acc1);

                const float16_t4 a2 = A_lds[ldsRow + 2u][k4];
                acc2 = mad(a2.xxxx, b0, acc2);
                acc2 = mad(a2.yyyy, b1, acc2);
                acc2 = mad(a2.zzzz, b2, acc2);
                acc2 = mad(a2.wwww, b3, acc2);

                const float16_t4 a3 = A_lds[ldsRow + 3u][k4];
                acc3 = mad(a3.xxxx, b0, acc3);
                acc3 = mad(a3.yyyy, b1, acc3);
                acc3 = mad(a3.zzzz, b2, acc3);
                acc3 = mad(a3.wwww, b3, acc3);
            }

            GroupMemoryBarrierWithGroupSync();
        }
    }

    if (col0 < N)
    {
        RWBuffer<uint4> bufC = ResourceDescriptorHeap[min(table_word(tab0, 32u), NULL_VIEW_SLOT)];
        const uint cColOff = col0 + c_off;

        if (row0 < M)
        {
            const uint idx = min((row0 * N + cColOff) >> 2u, BUF_MAX_ELEM);
            bufC[idx] = pack_f16x4(unpack_f16x4(bufC[idx]) + acc0);
        }
        const uint row1 = row0 | 1u;
        if (row1 < M)
        {
            const uint idx = min((row1 * N + cColOff) >> 2u, BUF_MAX_ELEM);
            bufC[idx] = pack_f16x4(unpack_f16x4(bufC[idx]) + acc1);
        }
        const uint row2 = row0 | 2u;
        if (row2 < M)
        {
            const uint idx = min((row2 * N + cColOff) >> 2u, BUF_MAX_ELEM);
            bufC[idx] = pack_f16x4(unpack_f16x4(bufC[idx]) + acc2);
        }
        const uint row3 = row0 | 3u;
        if (row3 < M)
        {
            const uint idx = min((row3 * N + cColOff) >> 2u, BUF_MAX_ELEM);
            bufC[idx] = pack_f16x4(unpack_f16x4(bufC[idx]) + acc3);
        }
    }
}
