/// The iridescent bubble's picture, in Metal Shading Language. The app
/// compiles this text itself when the orb first appears (see
/// OrbShaderView.swift), so building the app needs no shader compiler.
enum BubbleShader {
    static let source = """
#include <metal_stdlib>
using namespace metal;

// The iridescent bubble, computed pixel by pixel. Nothing in it has a hard
// edge: the shell is a handful of soft crescents that slide over each
// other, each drawn at a slightly different size per colour channel so its
// edges split into fringes; the inside is a warm cloud and a bright core,
// twisted together; sparks and the gold tool band are added on top.
// Ported from the design canvas ("Orb — iridescent bubble").

static float bubbleStep(float a, float b, float x) {
    float t = clamp((x - a) / (b - a), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

static float bubbleHash(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float bubbleNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = bubbleHash(i);
    float b = bubbleHash(i + float2(1.0, 0.0));
    float c = bubbleHash(i + float2(0.0, 1.0));
    float d = bubbleHash(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static float bubbleFbm(float2 p) {
    return (bubbleNoise(p) + 0.5 * bubbleNoise(p * 2.03 + float2(11.7, 3.1))) / 1.5;
}

// v turned by the angle a, counter-clockwise.
static float2 bubbleTurn(float2 v, float a) {
    float c = cos(a);
    float s = sin(a);
    return float2(c * v.x - s * v.y, s * v.x + c * v.y);
}

// One crescent: a soft ring of radius r and width w around c, kept only
// near the angle ang. fr spreads the three colour channels apart.
static float3 bubbleArc(float2 p, float2 c, float r, float w, float ang, float spread, float fr, float disp) {
    float2 q = p - c;
    float l = length(q);
    float x = atan2(q.y, q.x) - ang + 3.14159;
    float da = abs(x - 6.28318 * floor(x / 6.28318) - 3.14159);
    float m = 1.0 - bubbleStep(spread * 0.4, spread, da);
    float3 rr = r * (1.0 + disp * fr * float3(-1.0, 0.0, 1.0));
    float3 e = (float3(l) - rr) / (w * (0.4 + 0.6 * m));
    return exp(-e * e) * m;
}

// The colour c, more saturated (k above 1) or less.
static float3 bubbleDeep(float3 c, float k) {
    float l = dot(c, float3(0.3, 0.59, 0.11));
    return max(mix(float3(l), c, k), 0.0);
}

struct BubbleOut {
    float4 position [[position]];
};

// One triangle that covers the whole view.
vertex BubbleOut bubbleVertex(uint vid [[vertex_id]]) {
    float2 corners[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    BubbleOut out;
    out.position = float4(corners[vid], 0.0, 1.0);
    return out;
}

// n: the numbers of BubblePainter.values, in that order. The first three
// place the design in the view: the centre in pixels, then pixels per unit
// of the design (the design's canvas is one unit tall).
fragment half4 bubbleFragment(BubbleOut in [[stage_in]], constant float *n [[buffer(0)]]) {
    float2 position = in.position.xy;
    float t = n[3];
    float st = n[4];
    float R = n[5];
    float energy = n[6];
    float lv = n[7];
    float sparks = n[8];
    float disp = n[9];
    float fl = n[10];
    float3 c0 = float3(n[11], n[12], n[13]);
    float3 c1 = float3(n[14], n[15], n[16]);
    float3 c2 = float3(n[17], n[18], n[19]);
    float3 c3 = float3(n[20], n[21], n[22]);

    float2 uv = float2(position.x - n[0], n[1] - position.y) / n[2];
    float2 p = uv / R;
    float d = length(p);
    float3 white = float3(1.0);
    float3 col = float3(0.0);
    if (d < 1.3) {
        float3 ice = mix(c3, white, 0.75);
        float2 w = float2(bubbleFbm(p * 1.3 + float2(0.0, t * 0.45)),
                          bubbleFbm(p * 1.3 + float2(4.1, -t * 0.38))) - 0.5;
        float2 e = p + 0.05 * w;
        float3 shell = float3(0.0);
        shell += bubbleArc(e, 0.04 * float2(cos(t * 0.5), sin(t * 0.5)), 0.93, 0.13, -0.2 + 0.6 * sin(t * 0.37), 2.1, -0.6, disp) * c0 * (1.9 + 0.4 * fl);
        shell += bubbleArc(e, 0.02 * float2(cos(t * 0.6 + 2.0), sin(t * 0.6 + 2.0)), 0.985, 0.04, 3.05 + 0.5 * sin(t * 0.45 + 1.0), 1.3, 1.0, disp) * bubbleDeep(c2, 1.4) * 0.85;
        shell += bubbleArc(e, float2(0.02, 0.03) + 0.03 * float2(sin(t * 0.41), cos(t * 0.47)), 0.93, 0.08, 3.85 + 0.45 * sin(t * 0.33), 1.1, 0.8, disp) * bubbleDeep(c2, 1.15) * 1.0;
        shell += bubbleArc(e, float2(0.0, 0.06) + 0.04 * float2(cos(t * 0.35), sin(t * 0.43)), 0.83, 0.12 * (1.0 + 0.1 * fl), 5.0 + 0.5 * sin(t * 0.4 + 2.0), 1.7, 0.5, disp) * ice * (0.95 + 0.25 * fl);
        shell += bubbleArc(e, float2(-0.03, 0.02), 0.94, 0.07, 5.6 + 0.9 * sin(t * 0.29 + 0.5), 0.9, -1.0, disp) * mix(c3, c0, 0.3) * 0.95;
        float hs = 0.5 + 0.5 * sin(t * 0.6 + 2.0);
        float hl = hs * hs * hs * hs * hs * hs;
        float3 topc = mix(c0, c1, bubbleStep(0.5, 1.0, 0.5 + 0.5 * sin(t * 0.8)));
        shell += bubbleArc(e, float2(0.02, -0.03) + 0.03 * float2(cos(t * 0.52), sin(t * 0.44)), 0.95, 0.06, 1.9 + 0.7 * sin(t * 0.5), 1.15, 1.0, disp) * (topc + ice * hl * 0.9);
        shell += bubbleArc(e, float2(-0.04, -0.05), 0.82, 0.055, 2.2 + t * 0.22, 1.1, -1.0, disp) * c0 * 1.2;
        shell += bubbleArc(e, float2(0.05, 0.04), 0.74, 0.055, 4.0 - t * 0.3, 1.6, 1.0, disp) * mix(c1, ice, 0.5) * 0.6;
        shell += bubbleArc(e, float2(0.0), 1.0, 0.04, 0.9 + 0.6 * sin(t * 0.4), 0.7, 1.0, disp) * c2 * (0.5 + 0.7 * hl);

        float2 q = p + 0.3 * w;
        float dq = length(q);
        float2 s = bubbleTurn(q, 0.5 * sin(t * 0.55) + 0.2 * sin(t * 0.23 + 1.0) + 0.9 * (1.0 - min(dq, 1.0)));
        float2 cc = float2(0.207, 0.073) + 0.07 * float2(sin(t * 0.8), cos(t * 0.63));
        float cr = 0.45 * (1.0 + 0.08 * sin(t * 1.1) + 0.18 * lv + 0.07 * fl);
        float core = 1.0 - bubbleStep(cr * 0.25, cr, length(s - cc));
        core *= core;
        float2 bc = float2(0.14, 0.31) + 0.08 * float2(cos(t * 0.7), sin(t * 0.9));
        float cap = 1.0 - bubbleStep(0.06, 0.42, length(s - bc));
        float2 wc = float2(-0.18, -0.252) + 0.07 * float2(cos(t * 0.6 + 1.0), sin(t * 0.75));
        float warm = 1.0 - bubbleStep(0.04, 0.74 * (1.0 + 0.1 * sin(t * 0.9 + 2.0)), length(s - wc));
        warm *= warm;
        float3 warmCol = mix(bubbleDeep(c2, 2.4) * 0.3, bubbleDeep(c2, 1.8) * 0.8, warm);
        float2 br = p - float2(0.25, -0.46);
        float bridge = exp(-dot(br, br) / 0.13);
        float3 inner = warmCol * warm * 1.05 + mix(c0, c3, 0.35) * cap * 1.8 * (1.0 - 0.75 * core);
        inner += ice * (core * (1.55 + 0.4 * lv + 0.25 * fl) + bridge * (0.5 + 0.25 * fl));
        float rimMask = 1.0 - bubbleStep(0.98, 1.22, d);
        float innerMask = 1.0 - bubbleStep(0.72, 0.98, d);
        col = (shell * rimMask + inner * innerMask) * energy;
        col += c0 * 0.05 * energy * exp(-max(d - 0.95, 0.0) * 7.0);

        if (sparks > 0.01 && d < 0.95) {
            // Sparks: a dense cluster of small soft dots drifting out of one
            // point, plus faster ones that grow, blur and trail a comet tail
            // near the shell.
            float3 spark = float3(0.0);
            // Where each spark is, which way it flies, how long its tail
            // and how bright it is come ready-made from the painter, ten
            // numbers a spark from n[29] on: only the distance from this
            // pixel is worked out here.
            for (int i = 0; i < 96; i++) {
                int o = 29 + i * 10;
                float2 rel = p - float2(n[o], n[o + 1]);
                float tail = n[o + 4];
                float reach = tail + n[o + 6];
                if (dot(rel, rel) >= reach * reach) { continue; }
                float2 dir = float2(n[o + 2], n[o + 3]);
                float along = dot(rel, dir);
                float across = dot(rel, float2(-dir.y, dir.x));
                float k = clamp(-along / tail, 0.0, 1.0);
                float ds = length(float2(along + k * tail, across));
                float kt = k * n[o + 5];
                float sz = n[o + 6] * (1.0 - 0.55 * kt);
                float g = (1.0 - bubbleStep(0.25 * sz, sz, ds)) * (1.0 - kt) * (1.0 - 0.5 * kt);
                spark += float3(n[o + 7], n[o + 8], n[o + 9]) * g;
            }
            col += spark * 2.1 * sparks * energy * (1.0 - bubbleStep(0.74, 0.92, d));
        }
    }
    col = 1.0 - exp(-col * 1.45);

    // The workshop cue: a gold band on a tilted orbit around the bubble.
    // n[23...26]: presence, how settled it is, the angle of its bright
    // head, the pulse when the tool becomes ready. n[27], n[28]: tilt, roll.
    float cp = n[23];
    if (cp > 0.005) {
        float settle = n[24];
        float pulse = n[26];
        float3 gold = float3(1.0, 0.83, 0.47);
        float3 amber = float3(1.0, 0.66, 0.22);
        float rad = 1.17 * (0.45 + 0.55 * cp);
        float2 pr = bubbleTurn(p, -n[28]);
        float2 pe = float2(pr.x, pr.y / max(cos(n[27]), 0.12));
        float le = length(pe);
        float th = atan2(pe.y, pe.x);
        float u = clamp(0.5 + 0.5 * cos(th - n[25]), 0.0001, 1.0);
        float base = 0.05 + 0.5 * settle;
        float it = base + (1.0 - base) * pow(u, 2.4 - 0.8 * settle);
        float bw = 0.026 + 0.03 * it;
        float e1 = (le - rad) / bw;
        float e2 = (le - rad) / (bw * 2.6);
        float hidden = bubbleStep(-0.12, 0.12, sin(th)) * (1.0 - bubbleStep(0.9, 1.05, d));
        float vis = cp * (1.0 - 0.94 * hidden);
        float3 gcol = mix(amber, gold, it) * (1.0 + 0.5 * pulse);
        col = mix(col, gcol, clamp(exp(-e1 * e1) * it * vis * 1.15, 0.0, 0.94));
        col += gcol * exp(-e2 * e2) * it * vis * 0.16;
        float away = 1.0 - pulse;
        float e3 = (le - rad * (1.0 + 0.22 * away)) / (0.06 + 0.14 * away);
        col += amber * exp(-e3 * e3) * pulse * 0.3 * vis;
    }

    // Fade to nothing before the edge of the canvas, then a grain of noise
    // so the soft glow does not band.
    float m = max(abs(uv.x), abs(uv.y));
    col *= 1.0 - bubbleStep(0.44, 0.5, m);
    col += (bubbleHash(position + fract(st)) - 0.5) / 255.0 * step(0.004, max(col.r, max(col.g, col.b)));
    col = clamp(col, 0.0, 1.0);
    // The bubble is light only: it is added to the ground behind it.
    return half4(half3(col), half(max(col.r, max(col.g, col.b))));
}
"""
}
