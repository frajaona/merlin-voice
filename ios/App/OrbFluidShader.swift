/// The fluid-glass orb's picture, in Metal Shading Language. The app
/// compiles this text itself when the orb first appears (see
/// OrbShaderView.swift), so building the app needs no shader compiler.
enum FluidShader {
    static let source = """
#include <metal_stdlib>
using namespace metal;

// The fluid-glass orb, one function per pixel: a frosted shell, a core of
// colour folded by a twice-warped noise field, a glow underneath, and the
// workshop cue as a gold band on a tilted orbit. Ported from the design
// canvas ("Orb — fluid glass"), dark ground only.

static float fluidStep(float a, float b, float x) {
    float t = clamp((x - a) / (b - a), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

static float fluidHash(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float fluidNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = fluidHash(i);
    float b = fluidHash(i + float2(1.0, 0.0));
    float c = fluidHash(i + float2(0.0, 1.0));
    float d = fluidHash(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static float fluidFbm(float2 p) {
    float amp = 0.5;
    float sum = 0.0;
    for (int i = 0; i < 3; i++) {
        sum += amp * fluidNoise(p);
        p = float2(0.8 * p.x - 0.6 * p.y, 0.6 * p.x + 0.8 * p.y) * 2.03 + float2(11.7, 3.1);
        amp *= 0.5;
    }
    return sum / 0.875;
}

// Distance to an ellipse of half-axes A and B, to first order.
static float fluidRing(float2 e, float A, float B) {
    float2 en = e / float2(A, B);
    float2 gr = 2.0 * en / float2(A, B);
    return abs(dot(en, en) - 1.0) / max(length(gr), 0.0001);
}

// position: pixels. centre: the orb's centre. unit: pixels per unit of the
// design (the design's canvas is one unit tall). pixel: one and a half
// pixels, in units. The rest is the animation, frame by frame.
static half4 orbFluid(float2 position, float2 centre, float unit, float pixel, float grainSeed,
                                float t, float R, float turb, float bright, float lv,
                                float cue, float settle, float head, float flash, float roll, float flatness,
                                float3 c0, float3 c1, float3 c2, float3 c3) {
    // Fold depth (shadows, lit edges, darker glass): 0 is flat, 1 is stark.
    const float hi = 0.45;
    float2 uv = float2(position.x - centre.x, centre.y - position.y) / unit;
    float d = length(uv);
    float px = pixel;
    float3 white = float3(1.0);
    float3 tint = mix(mix(c0, c3, 0.5), mix(c1, c3, 0.5), hi);

    // The pool of light under the ball and the halo around it.
    float2 sp = (uv - float2(0.0, -0.62 * R)) * float2(1.0, 1.2);
    float sh = exp(-dot(sp, sp) / (R * R * 0.42));
    float halo = exp(-max(d - R, 0.0) / (R * 0.28));
    float3 col = tint * (sh * 0.5 + halo * 0.16) * bright;

    float shell = fluidStep(R + px, R - px, d);
    if (shell > 0.0) {
        float rn = d / R;
        float3 glass = tint * (mix(0.24, 0.08, hi) + 0.2 * rn * rn * rn);
        float3 body = glass;
        float2 q = uv / (R * 0.92);
        float dq = length(q);
        if (dq < 1.0) {
            float zc = sqrt(1.0 - dq * dq);
            float2 p = q * (1.0 - 0.22 * zc);
            float2 w = float2(fluidFbm(p * 1.1 + float2(0.0, t * 0.5)),
                              fluidFbm(p * 1.1 + float2(5.2, 1.3) - float2(t * 0.42, 0.0))) - 0.5;
            float2 pw = p + 1.5 * turb * w;
            float f = fluidFbm(pw * 1.3 + float2(3.0, 7.0) + t * 0.12);
            float3 c = mix(c0, c3, fluidStep(0.3, 0.7, f));
            // Four sheets of colour sliding over each other: each has a lit
            // edge and throws a shadow on what is under it.
            for (int k = 0; k < 4; k++) {
                float fk = float(k);
                float sgn = (k % 2 == 0) ? 1.0 : -1.0;
                float ang = sgn * t * (0.3 + 0.11 * fk) + fk * 2.1;
                float s = dot(pw, float2(cos(ang), sin(ang))) + 0.28 * sin(t * 0.6 + fk * 1.7);
                s += 0.7 * turb * (fluidFbm(pw * 0.9 + fk * 7.3 + t * 0.2) - 0.5);
                float shd = fluidStep(-0.32, 0.0, s) * (1.0 - fluidStep(0.0, 0.03, s));
                c *= 1.0 - 0.55 * hi * shd;
                float fold = fluidStep(0.0, mix(0.05, 0.03, hi), s) * exp(-s * 2.4);
                float lip = fluidStep(0.0, 0.03, s) * (1.0 - fluidStep(0.03, 0.14, s));
                float3 lc = c1;
                if (k == 1) { lc = c2; }
                if (k == 2) { lc = mix(c1, white, 0.3); }
                if (k == 3) { lc = c3; }
                c = mix(c, lc, fold * mix(0.8, 0.92, hi));
                c = mix(c, white, lip * 0.2 * hi);
            }
            float2 hc = q - float2(0.04, 0.12) - 0.35 * w;
            c = mix(c, mix(c2, white, 0.45), mix(0.5, 0.28, hi) * exp(-dot(hc, hc) * mix(5.0, 8.0, hi)));
            c = mix(c, white, lv * 0.35 * exp(-dq * dq * 3.0));
            float haze = fluidStep(0.2, 1.1, dot(q, normalize(float2(0.55, 0.75))));
            c = mix(c, white, haze * 0.1 * (1.0 - 0.8 * hi));
            float lum = dot(c, float3(0.299, 0.587, 0.114));
            c = mix(c, clamp(mix(float3(lum), c, 1.25), 0.0, 1.0), hi);
            c *= mix(1.0, 0.5 + 0.5 * fluidStep(0.0, 0.75, zc), hi);
            c = mix(glass, c, clamp(bright, 0.0, 1.0));
            body = mix(glass, c, fluidStep(1.0, 0.7, dq));
        }
        float rim = fluidStep(0.955, 0.995, rn);
        body = body + (tint * mix(0.4, 0.7, hi) + white * mix(0.12, 0.3, hi)) * rim * bright;
        float2 gl = (uv - float2(-0.36, 0.5) * R) / R;
        gl = float2(gl.x * 0.8 + gl.y * 0.6, gl.y * 0.8 - gl.x * 0.6);
        body = mix(body, white, 0.22 * hi * bright * exp(-(gl.x * gl.x * 5.0 + gl.y * gl.y * 30.0)));
        col = mix(col, body, shell);
    }

    // The workshop cue: a gold band on a tilted orbit around the ball. Its
    // far half passes behind the glass, its near half in front.
    if (cue > 0.003) {
        float cr = cos(roll);
        float sr = sin(roll);
        float2 e = float2(uv.x * cr + uv.y * sr, uv.y * cr - uv.x * sr);
        float A = R * mix(1.2, 1.32, settle) * (0.4 + 0.6 * cue);
        float B = A * flatness;
        float dist = fluidRing(e, A, B);
        float th = atan2(e.y / B, e.x / A);
        float front = 0.5 - 0.5 * sin(th);
        float base = mix(0.04, 0.7, settle);
        float it = base + (1.0 - base) * pow(0.5 + 0.5 * cos(th - head), 2.2);
        float w = R * (0.014 + 0.022 * front) * (0.5 + 0.5 * it) * (1.0 + 0.5 * lv);
        float band = fluidStep(w + px, w - px, dist);
        float behind = fluidStep(R + px, R - px, d) * fluidStep(0.0, 0.25, sin(th));
        float show = cue * (1.0 - 0.92 * behind) * (0.55 + 0.45 * front);
        float3 gold = float3(1.0, 0.83, 0.47);
        float3 lit = mix(gold, white, 0.32 * it * (1.0 - dist / max(w, 0.0001)));
        float glowNear = exp(-dist / (R * 0.07)) * show * it * (0.3 + 0.6 * flash);
        float grow = 1.0 + 0.25 * (1.0 - flash);
        float wave = exp(-fluidRing(e, A * grow, B * grow) / (R * 0.05)) * flash * cue * (1.0 - behind);
        col = col + gold * (glowNear + 0.6 * wave);
        col = mix(col, lit, band * show * min(1.0, it * 1.6));
    }

    // Fade to nothing before the edge of the canvas, then a grain of noise
    // so the soft glow does not band.
    float edge = fluidStep(0.5, 0.44, max(abs(uv.x), abs(uv.y)));
    col *= edge;
    float lit = max(col.r, max(col.g, col.b));
    col += (fluidHash(position * 3.0 + grainSeed) - 0.5) / 255.0 * edge * step(0.004, lit);
    col = clamp(col, 0.0, 1.0);
    // Opaque inside the glass, light added to the ground outside it.
    float alpha = clamp(max(shell * edge, max(col.r, max(col.g, col.b))), 0.0, 1.0);
    return half4(half3(col), half(alpha));
}

struct FluidOut {
    float4 position [[position]];
};

// One triangle that covers the whole view.
vertex FluidOut fluidVertex(uint vid [[vertex_id]]) {
    float2 corners[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    FluidOut out;
    out.position = float4(corners[vid], 0.0, 1.0);
    return out;
}

// u: the 28 numbers of FluidFrame.values, in that order.
fragment half4 fluidFragment(FluidOut in [[stage_in]], constant float *u [[buffer(0)]]) {
    return orbFluid(in.position.xy, float2(u[0], u[1]), u[2], u[3], u[4], u[5], u[6], u[7], u[8], u[9],
                    u[10], u[11], u[12], u[13], u[14], u[15],
                    float3(u[16], u[17], u[18]), float3(u[19], u[20], u[21]),
                    float3(u[22], u[23], u[24]), float3(u[25], u[26], u[27]));
}
"""
}
