#include <metal_stdlib>
using namespace metal;

// The PS3 XMB wave, after linkev/PlayStation-3-XMB (ps3xmbwave/spline.js, spline-reverse.js,
// spline-settings.js, particles.js and particles-settings.js; MIT licence, Copyright (c) 2025
// Mart). A 100×100 grid is a sheet whose height comes from travelling sines; seen flat on, its
// folds and edges catch a Fresnel rim, white over a gradient, with highlights along its edges and
// sparkles drifting around it. The original builds its height field on the CPU (a B-spline through
// 28 control points per row, plus a small reverse-engineered kernel term); here the sines are
// evaluated in the vertex shader, without the kernel term (gain 0.04). On top of the original's
// motion, a second band travels against the first and slow sines (periods of 40–80s) vary the
// sheet's amplitudes, wavelengths and twist, so the strands' arrangement keeps changing rather
// than only sliding.

namespace {
    float hash(float2 p) {
        return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
    }

    float3 toOKLab(float3 c) {
        float3 lms = float3(
            0.4122214708 * c.r + 0.5363325363 * c.g + 0.0514459929 * c.b,
            0.2119034982 * c.r + 0.6806995451 * c.g + 0.1073969566 * c.b,
            0.0883024619 * c.r + 0.2817188376 * c.g + 0.6299787005 * c.b
        );
        lms = sign(lms) * pow(abs(lms), float3(1.0 / 3.0));
        return float3(
            0.2104542553 * lms.x + 0.7936177850 * lms.y - 0.0040720468 * lms.z,
            1.9779984951 * lms.x - 2.4285922050 * lms.y + 0.4505937099 * lms.z,
            0.0259040371 * lms.x + 0.7827717662 * lms.y - 0.8086757660 * lms.z
        );
    }

    float3 fromOKLab(float3 lab) {
        float3 lms = float3(
            lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z,
            lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z,
            lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z
        );
        lms = lms * lms * lms;
        return float3(
            4.0767416621 * lms.x - 3.3077115913 * lms.y + 0.2309699292 * lms.z,
            -1.2684380046 * lms.x + 2.6097574011 * lms.y - 0.3413193965 * lms.z,
            -0.0041960863 * lms.x - 0.7034186147 * lms.y + 1.7076147010 * lms.z
        );
    }

    float3 decode(float3 c) {
        c = clamp(c, 0.0, 1.0);
        return select(pow((c + 0.055) / 1.055, float3(2.4)), c / 12.92, c <= 0.04045);
    }

    float3 encode(float3 c) {
        c = clamp(c, 0.0, 1.0);
        return select(1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, c * 12.92, c <= 0.0031308);
    }

    // spline-settings.js
    constant float flowSpeed = 0.18;
    constant float tension = 0.12;
    constant float damping = 0.0001;
    constant float waveLength = 0.306001;
    constant float spacing = 407.658;
    constant float bandAmplitude = 0.2;
    constant float bandSecondaryFreq = 7.0;
    constant float bandSecondaryAmp = 0.025;
    constant float travelSpeed1 = 0.25;
    constant float travelAmp1 = 0.014;
    constant float travelSpeed2 = 0.15;
    constant float travelAmp2 = 0.008;
    constant float perturbation = 0.0998587;
    constant float perturbationScale = 0.07;
    constant float waveCosAmp = 0.09;
    constant float waveBias = -0.1;
    constant float waveHeightScale = 0.5;
    constant float waveSoftClip = 0.22;
    constant float pipelineBlend = 0.45;
    constant float fresnelPower = 4.0;
    constant float fresnelScale = 0.5;
    constant float opacity = 0.7;
    constant float brightness = 0.98;
    constant float zDetailScale = 0.08;
    constant float3 ffdScale1 = float3(5.67726, 1.00077, 1.0);
    constant float3 ffdScale2 = float3(2.82755, 1.27579, 2.88782);
    constant float3 ffdOffset = float3(0.0, -0.469999, 0.0);
    constant float ffdYAmp = 0.05;
    constant float ffdZAmp = 0.06;
    constant uint gridSize = 100;
    /// The sheet's height is scaled by this and it's moved down by this (in clip space).
    constant float amplitude = 1.6;
    constant float sheetOffset = -0.3;

    /// A slow variation around 1, by `amount`, with period `period` seconds.
    float vary(float t, float period, float phase, float amount) {
        return 1.0 + amount * sin(t * 6.2832 / period + phase);
    }

    /// The height field (`writeDisplacementTexture`) at `x` (0–1 across) and `z` (−1–1).
    float displacement(float x, float z, float flow, float t) {
        // The original's one band travels a cycle in about 140s, so its strands' arrangement looked
        // fixed. Here two bands at different wavelengths travel opposite ways (cycles of about 50s
        // and 75s), so where the strands cross keeps moving, and how far the sheet twists across
        // swings between nearly flat and strongly twisted.
        float twist = 1.7 * vary(t, 47.0, 0.0, 0.75);
        float counterTwist = 1.3 * vary(t, 61.0, 2.4, 0.7);
        float wavelength = 6.2 * vary(t, 67.0, 1.3, 0.25);
        float band = sin(t * 0.12 + z * twist + x * wavelength) * 0.65
            + sin(x * wavelength * 0.55 - z * counterTwist - t * 0.085 + 1.3) * 0.45;
        float core = band * bandAmplitude * vary(t, 41.0, 2.1, 0.3)
            + cos(z * bandSecondaryFreq + x * 4.8 + flow * 0.09) * bandSecondaryAmp;
        float legacy = sin((x * M_PI_F * 1.3 + z * 0.8) - flow * travelSpeed1) * travelAmp1 * tension
            + sin((x * M_PI_F * 2.8 - z * 1.2) + flow * travelSpeed2) * travelAmp2
            + perturbation * perturbationScale * sin((x * (4.0 + waveLength * 2.0) + z * 4.0 - flow * 0.6) * (spacing * 0.01));
        return core * pipelineBlend + legacy * (1.0 - pipelineBlend);
    }

    /// Where the sheet's point at `grid` (x across, z through the sheet, both −1–1) is, in clip
    /// space; z is depth, only used for the rim's normals.
    float3 sheetPoint(float2 grid, float t, float pulse) {
        float flow = t * flowSpeed;
        float2 uv = (grid + 1.0) * 0.5;
        float3 p = float3(grid.x, displacement(uv.x, grid.y, flow, t), grid.y);
        float3 ffd1 = p * ffdScale1 + ffdOffset;
        float3 ffd2 = p * ffdScale2 + ffdOffset;
        p.y += sin(ffd1.x + t * flowSpeed) * ffdYAmp * vary(t, 53.0, 0.7, 0.6);
        p.z += cos(ffd2.z + t * flowSpeed) * ffdZAmp * vary(t, 71.0, 2.9, 0.5);
        float baseWave = cos(p.x * 2.0 * vary(t, 83.0, 4.0, 0.3) - t * 0.5) * waveCosAmp * vary(t, 43.0, 5.2, 0.5) + waveBias;
        baseWave *= 1.0 - damping;
        baseWave += tension * sin(p.x * waveLength + t * flowSpeed * 0.25);
        float structured = perturbation * perturbationScale * (
            sin((p.x * waveLength * 6.0 + p.z * 0.5) * spacing * 0.01 + t * flowSpeed * 0.7) * 0.5 +
            sin((p.x * waveLength * 10.0 - p.z * 0.8) * spacing * 0.005 - t * flowSpeed * 0.35) * 0.25
        );
        // A little taller on the beat.
        float total = (baseWave + structured) * waveHeightScale * (1.0 + 0.15 * pulse);
        total = waveSoftClip * tanh(total / max(waveSoftClip, 1e-4));
        p.y -= total;
        // A slow swell along the sheet and a gentle tilt, so it doesn't sit level.
        p.y += 0.05 * sin(p.x * 1.3 + t * 0.06) * sin(t * 6.2832 / 89.0)
            + 0.04 * p.x * sin(t * 6.2832 / 307.0 + 1.0);
        p.z -= displacement(fract(uv.x - t * flowSpeed * 0.04), grid.y, flow, t) * zDetailScale;
        // Bigger than the original's, and lower in the view.
        p.y = p.y * amplitude + sheetOffset;
        return p;
    }
}

struct WaveVertex {
    float4 position [[position]];
    float3 surface;
};

/// The gradient behind the wave, from the `dominant` colour (the original's default is a blue at
/// 9% at the top and 62% at the bottom; that top read as nearly black, so it's lighter here). The colour is first set to a mid lightness and given
/// some chroma, so pale and dark artwork give the same depth.
fragment half4 xmbBackgroundFragment(
    float4 position [[position]],
    constant float4 &geometry [[buffer(0)]],
    constant float4 &parameters [[buffer(1)]],
    constant float4 &dominant [[buffer(2)]]
) {
    float2 p = position.xy * geometry.zw;
    float y = p.y / geometry.y;
    float3 lab = toOKLab(decode(dominant.rgb));
    float chroma = length(lab.yz);
    // Greys stay grey.
    float2 hue = chroma > 0.012 ? lab.yz / chroma * max(chroma, 0.12) : lab.yz;
    float3 base = encode(fromOKLab(float3(0.62, hue)));
    float3 top = base * 0.3;
    float3 bottom = base * 0.72;
    float g = smoothstep(0.0, 1.0, y);
    float3 rgb = mix(top, bottom, g);
    rgb += (hash(p + fract(parameters.x)) - 0.5) / 255.0;
    return half4(half3(rgb), 1.0h);
}

/// The wave sheet, as triangles over a `gridSize`² grid, one vertex per id.
vertex WaveVertex xmbWaveVertex(
    uint id [[vertex_id]],
    constant float4 &parameters [[buffer(1)]]
) {
    uint triangle = id / 3;
    uint corner = id % 3;
    uint quad = triangle / 2;
    uint cells = gridSize - 1;
    uint2 cell = uint2(quad % cells, quad / cells);
    const uint2 corners[6] = { uint2(0, 0), uint2(1, 0), uint2(0, 1), uint2(1, 0), uint2(1, 1), uint2(0, 1) };
    uint2 point = cell + corners[(triangle % 2) * 3 + corner];
    float2 grid = float2(point) / float(cells) * 2.0 - 1.0;
    float3 p = sheetPoint(grid, parameters.x, parameters.y);
    WaveVertex out;
    out.position = float4(p.x, p.y, 0.5, 1.0);
    out.surface = p;
    return out;
}

/// White, as opaque as the sheet is turned away from the viewer (a Fresnel rim), so its folds and
/// edges glow. Brighter on the beat.
fragment half4 xmbWaveFragment(
    WaveVertex in [[stage_in]],
    constant float4 &parameters [[buffer(1)]]
) {
    float3 dx = dfdx(in.surface);
    // WebGL's dFdy runs up the screen, Metal's down.
    float3 dy = -dfdy(in.surface);
    float3 normal = cross(dx, dy);
    float3 n = length(normal) > 1e-12 ? normalize(normal) : float3(0.0, 0.0, 1.0);
    float fresnel = fresnelScale * pow(1.0 + dot(float3(0.0, 0.0, -1.0), n), fresnelPower);
    float alpha = clamp(fresnel * opacity * brightness * (1.0 + 0.4 * parameters.y), 0.0, 1.0);
    return half4(1.0h, 1.0h, 1.0h, half(alpha));
}

// Highlights along the sheet's edges (its first and last rows) and, dimmer, through its middle:
// a thin core with a soft glow, mostly below, in a light shade of the main colour, added to
// what's below.
namespace {
    constant uint glowSegments = 200;
    /// The glow's reach above and below the line, as shares of the view's height.
    constant float glowAbove = 0.025;
    constant float glowBelow = 0.08;
}

struct GlowVertex {
    float4 position [[position]];
    /// Distance from the line, as a share of the view's height; negative above.
    float across;
    float strength;
};

vertex GlowVertex xmbGlowVertex(
    uint id [[vertex_id]],
    constant float4 &parameters [[buffer(1)]]
) {
    uint line = id / (glowSegments * 6);
    uint index = id % (glowSegments * 6);
    uint segment = index / 6;
    // Two triangles per segment, from its start (0) or end (1), above (0) or below (1) the line.
    const uint2 corners[6] = { uint2(0, 0), uint2(1, 0), uint2(0, 1), uint2(1, 0), uint2(1, 1), uint2(0, 1) };
    uint2 c = corners[index % 6];
    float x = float(segment + c.x) / float(glowSegments) * 2.0 - 1.0;
    float z = line == 0 ? -1.0 : (line == 1 ? 1.0 : 0.0);
    float3 p = sheetPoint(float2(x, z), parameters.x, parameters.y);
    float across = c.y == 0 ? -glowAbove : glowBelow;

    GlowVertex out;
    // Clip space spans 2 view heights' worth, and runs up.
    out.position = float4(p.x, p.y - across * 2.0, 0.5, 1.0);
    out.across = across;
    out.strength = line == 2 ? 0.45 : 1.0;
    return out;
}

fragment half4 xmbGlowFragment(
    GlowVertex in [[stage_in]],
    constant float4 &parameters [[buffer(1)]],
    constant float4 &dominant [[buffer(2)]]
) {
    float d = in.across;
    float core = exp(-pow(d / 0.0016, 2.0));
    float glow = d < 0.0 ? exp(-pow(d / 0.008, 2.0)) : exp(-pow(d / 0.03, 2.0));
    float3 lab = toOKLab(decode(dominant.rgb));
    float3 tint = encode(fromOKLab(float3(0.9, lab.yz * 0.6)));
    float3 color = mix(float3(1.0), tint, 0.45);
    float light = (core * 0.35 + glow * 0.13) * in.strength * (1.0 + 0.5 * parameters.y);
    return half4(half3(color * light), 1.0h);
}

// particles.js and particles-settings.js
namespace {
    constant float sparkleFlow = 0.18;
    constant float sparkleOpacity = 0.75;
    constant float sparkleSizeBase = 2.6;
    constant float sparkleSizeVariation = 1.5;

    float random(uint id, float salt) {
        return fract(sin(float(id) * 12.9898 + salt * 78.233) * 43758.5453);
    }
}

struct SparkleVertex {
    float4 position [[position]];
    float size [[point_size]];
    float alpha;
};

/// One sparkle per id, with fixed random seeds: it drifts across, wrapping at the edges, bobs
/// around the wave's band and twinkles on two blended sines. Sizes are the original's at 2× (it
/// sizes points in device pixels), so they're scaled by the drawable's pixels per point.
vertex SparkleVertex xmbSparkleVertex(
    uint id [[vertex_id]],
    constant float4 &geometry [[buffer(0)]],
    constant float4 &parameters [[buffer(1)]],
    constant float &pixelsPerPoint [[buffer(2)]]
) {
    float3 seed = float3(random(id, 1.0), random(id, 2.0), pow(random(id, 3.0), 8.0) + 0.1);
    // Started well in, as the original's clock is, so the drift is already spread out.
    float time = (parameters.x + 500.0) * sparkleFlow;
    float ratio = clamp(geometry.x / geometry.y, 1.0, 2.0) * 0.375;
    float x = fract(time * (seed.x - 0.5) / 15.0 + seed.y * 50.0) * 2.0 - 1.0;
    float y = sin(sign(seed.y) * time * (seed.y + 1.5) / 4.0 + seed.x * 100.0)
        / ((6.0 - seed.x * 4.0 * seed.y) / ratio);
    float twinkle = mix(
        sin(time * (seed.x + 0.5) * 12.0 + seed.y * 10.0),
        sin(time * (seed.y + 1.5) * 6.0 + seed.x * 4.0),
        y * 0.5 + 0.5) * seed.x + seed.y;

    SparkleVertex out;
    out.position = float4(x, y * 1.3 + sheetOffset, 0.5, 1.0);
    out.size = max((seed.z * sparkleSizeVariation + sparkleSizeBase) * 0.5 * pixelsPerPoint, 1.0);
    out.alpha = twinkle * twinkle * (1.0 - fract(seed.x + time * 0.00285));
    return out;
}

/// A soft round dot, added to what's below. A little brighter on the beat.
fragment half4 xmbSparkleFragment(
    SparkleVertex in [[stage_in]],
    float2 point [[point_coord]],
    constant float4 &parameters [[buffer(1)]]
) {
    float2 c = point * 2.0 - 1.0;
    float d = dot(c, c);
    if (d > 1.0) discard_fragment();
    float light = in.alpha * sparkleOpacity * (1.0 - d) * (1.0 - d) * (1.0 + 0.5 * parameters.y);
    return half4(half3(light), 1.0h);
}
