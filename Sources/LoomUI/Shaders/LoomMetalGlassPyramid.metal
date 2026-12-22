#include <metal_stdlib>
using namespace metal;

#pragma METAL fp math_mode(safe)

constexpr sampler sPix(coord::pixel, address::clamp_to_edge, filter::linear);
constexpr sampler sNorm(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::nearest);

kernel void lg_capture(texture2d<half, access::sample> src [[texture(0)]],
                       texture2d<half, access::write> dst [[texture(1)]],
                       constant float* P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(P[2]) || gid.y >= uint(P[3])) return;
    float cpx = P[4];
    float2 u0 = float2(P[0], P[1]);
    float2 pos = (u0 * cpx + 0.5 * cpx) + cpx * float2(gid);
    half4 v;
    if (P[5] < 0.5) {
        float2 lo = max(u0 * cpx, 0.0) + 0.5;
        float2 hi = float2(P[6], P[7]) - 0.5;
        v = src.sample(sPix, -float2(P[9], P[10]) + clamp(pos, lo, hi));
    } else {
        float o = cpx == 3.0 ? 0.81649658 : 0.25 * cpx;
        float oy = P[8] > 0.5 ? -o : o;
        half4 acc = fma(src.sample(sPix, -float2(P[9], P[10]) + pos + float2(-o, oy)), half4(0.25h), half4(0.0h));
        acc = fma(src.sample(sPix, -float2(P[9], P[10]) + pos + float2(o, oy)), half4(0.25h), acc);
        acc = fma(src.sample(sPix, -float2(P[9], P[10]) + pos + float2(-o, -oy)), half4(0.25h), acc);
        acc = fma(src.sample(sPix, -float2(P[9], P[10]) + pos + float2(o, -oy)), half4(0.25h), acc);
        v = acc;
    }
    dst.write(v, gid);
}

struct LGLossyV { float4 p [[position]]; };
vertex LGLossyV lg_lossy_vert(uint i [[vertex_id]]) {
    LGLossyV o; float2 t = float2((i << 1) & 2, i & 2); o.p = float4(t * 2.0 - 1.0, 0.0, 1.0); return o;
}
fragment half4 lg_lossy_frag(LGLossyV in [[stage_in]], texture2d<half, access::read> src [[texture(0)]],
                             constant uint& flip [[buffer(0)]]) {
    uint2 g = uint2(in.p.xy);
    return src.read(flip != 0 ? uint2(g.x, src.get_height() - 1 - g.y) : g);
}
kernel void lg_lossy_back(texture2d<half, access::read> src [[texture(0)]], texture2d<half, access::write> dst [[texture(1)]],
                          constant uint* P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    uint2 r = P[0] != 0 ? uint2(gid.x, dst.get_height() - 1 - gid.y) : gid;
    dst.write(src.read(r, P[1]), gid);
}

fragment half4 lg_lossy_cap_frag(LGLossyV in [[stage_in]], texture2d<half, access::read> src [[texture(0)]],
                                 constant uint* P [[buffer(0)]]) {
    uint2 g = uint2(in.p.xy);
    if (g.x >= P[0] || g.y >= P[1]) return half4(0.0h);
    return src.read(uint2(g.x, P[1] - 1 - g.y));
}
kernel void lg_lossy_cap_back(texture2d<half, access::read> src [[texture(0)]], texture2d<half, access::write> dst [[texture(1)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(src.read(uint2(gid.x, dst.get_height() - 1 - gid.y)), gid);
}

kernel void lg_copy_tex(texture2d<float, access::read> src [[texture(0)]],
                        texture2d<float, access::write> dst [[texture(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(src.read(gid), gid);
}

static half4 lg_fetch(texture2d<half, access::read> cap, int2 t, constant int* P) {
    int2 q = t + int2(P[0], P[1]);
    int2 hi = int2(P[2], P[3]);
    int mode = P[6];
    if (mode == 2) {
        q = select(q, -q, q < 0);
        q = select(q, 2 * hi - q, q > hi);
    } else if (mode == 0) {
        if (any(q < 0) || any(q > hi)) return half4(0.0h);
    }
    q = clamp(q, int2(0), hi);
    if (P[7] != 0) q.y = P[8] - 1 - q.y;
    return cap.read(uint2(q));
}

__attribute__((noinline)) static half4 lg_box(texture2d<half, access::read> cap, int2 s, constant int* P) {
    int2 t = 2 * s;
    half4 v00 = lg_fetch(cap, t, P);
    half4 v10 = lg_fetch(cap, t + int2(1, 0), P);
    half4 v01 = lg_fetch(cap, t + int2(0, 1), P);
    half4 v11 = lg_fetch(cap, t + int2(1, 1), P);
    return (((v01 + v11) + v10) + v00) * 0.25h;
}

static half4 lg_flush(half4 r) {
    half3 c = select(r.rgb, half3(0.0h), abs(r.rgb) < half3(0.0001h));
    return half4(c, r.a);
}

constant half W0 = 0.10546875h;
constant half W1 = 0.0902099609375h;
constant half W2 = 0.07708740234375h;
constant half W3 = 0.05633544921875h;

static half4 lg_diamond(half4 c, half4 ax1, half4 dg, half4 ax2) {
    return fma(ax2, half4(W3), fma(ax1, half4(W1), fma(dg, half4(W2), c * W0)));
}

kernel void lg_copy_base(texture2d<half, access::read> cap [[texture(0)]],
                         texture2d<half, access::write> dst [[texture(1)]],
                         constant int* P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(P[4]) || gid.y >= uint(P[5])) return;
    int2 s = int2(gid);
    if (P[7] != 0) s.y = P[5] - 1 - s.y;
    dst.write(lg_fetch(cap, s, P), gid);
}

kernel void lg_copy_blur(texture2d<half, access::read> cap [[texture(0)]],
                         texture2d<half, access::write> dst [[texture(1)]],
                         constant int* P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(P[4]) || gid.y >= uint(P[5])) return;
    int2 s = int2(gid);
    if (P[7] != 0) s.y = P[5] - 1 - s.y;
    half4 c = lg_box(cap, s, P);
    half4 ax1 = ((lg_box(cap, s + int2(-1, 0), P) + lg_box(cap, s + int2(0, -1), P)) + lg_box(cap, s + int2(1, 0), P)) + lg_box(cap, s + int2(0, 1), P);
    half4 dg = ((lg_box(cap, s + int2(1, -1), P) + lg_box(cap, s + int2(-1, -1), P)) + lg_box(cap, s + int2(-1, 1), P)) + lg_box(cap, s + int2(1, 1), P);
    half4 ax2 = ((lg_box(cap, s + int2(-2, 0), P) + lg_box(cap, s + int2(0, -2), P)) + lg_box(cap, s + int2(2, 0), P)) + lg_box(cap, s + int2(0, 2), P);
    half4 r = lg_diamond(c, ax1, dg, ax2);
    dst.write(lg_flush(r), gid);
}

static half4 lg_tap(texture2d<half, access::sample> src, float2 base, float2 d, int2 o, bool flip) {
    float2 uv = base + float2(o) * d;
    if (flip) uv.y = 1.0 - uv.y;
    return src.sample(sNorm, uv, level(0.0));
}

kernel void lg_downsample(texture2d<half, access::sample> src [[texture(0)]],
                          texture2d<half, access::write> dst [[texture(1)]],
                          constant float* P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(P[0]) || gid.y >= uint(P[1])) return;
    float2 d = float2(P[2], P[3]);
    bool f = P[4] > 0.5;
    float2 g = float2(gid);
    if (f) g.y = P[1] - 1.0 - g.y;
    float2 b = d * (g + 0.5);
    half4 c = lg_tap(src, b, d, int2(0, 0), f);
    half4 dg = ((lg_tap(src, b, d, int2(1, -1), f) + lg_tap(src, b, d, int2(-1, -1), f)) + lg_tap(src, b, d, int2(-1, 1), f)) + lg_tap(src, b, d, int2(1, 1), f);
    half4 ax1 = ((lg_tap(src, b, d, int2(-1, 0), f) + lg_tap(src, b, d, int2(0, -1), f)) + lg_tap(src, b, d, int2(1, 0), f)) + lg_tap(src, b, d, int2(0, 1), f);
    half4 ax2 = ((lg_tap(src, b, d, int2(-2, 0), f) + lg_tap(src, b, d, int2(0, -2), f)) + lg_tap(src, b, d, int2(2, 0), f)) + lg_tap(src, b, d, int2(0, 2), f);
    half4 r = lg_diamond(c, ax1, dg, ax2);
    dst.write(lg_flush(r), gid);
}
