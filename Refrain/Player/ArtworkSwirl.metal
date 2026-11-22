#include <metal_stdlib>
using namespace metal;

namespace {
    float hash(float2 p) {
        return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
    }

    float2 rotate(float2 v, float angle) {
        float s = sin(angle), c = cos(angle);
        return float2(v.x * c - v.y * s, v.x * s + v.y * c);
    }

    /// The blurred artwork, smoothed further by averaging four taps a texel apart. With the
    /// backdrop's four box passes, the blur's sigma is about 3 texels.
    float3 artwork(texture2d<half> image, float2 uv) {
        constexpr sampler linear(address::clamp_to_edge, filter::linear);
        float texel = 1.0 / float(image.get_width());
        float3 sum = 0;
        sum += float3(image.sample(linear, uv + float2(-texel, -texel)).rgb);
        sum += float3(image.sample(linear, uv + float2(texel, -texel)).rgb);
        sum += float3(image.sample(linear, uv + float2(-texel, texel)).rgb);
        sum += float3(image.sample(linear, uv + float2(texel, texel)).rgb);
        return sum / 4;
    }

    /// Lays a spinning square copy of the artwork over `color`, with feathered edges standing in for
    /// the blur that softens them in Apple Music.
    float3 layer(float3 color, texture2d<half> image, float2 q, float2 center, float size, float angle) {
        float2 local = rotate(q - center, -angle);
        float edge = max(abs(local.x), abs(local.y)) / (size * 0.5);
        float coverage = 1.0 - smoothstep(0.4, 1.1, edge);
        return mix(color, artwork(image, local / size + 0.5), coverage);
    }
}

/// The background: Apple Music's swirled artwork, after Aadish Verma's reverse engineering, made
/// calmer and recoloured. Four copies of the artwork (125%, 80%, 50% and 25% of the
/// view's longer side) spin at Apple's speeds, the two small ones also circling, under a gentle twist
/// whose centre wanders (Apple twists 3.25 radians about the centre, which read as a spiral). `image`
/// is a tiny, pre-blurred copy of the artwork, so the blur is cheap. The result is saturated and
/// recoloured as one layer: the accent colours where it's closest to them (set by
/// `reference`), more on the beat (`pulse`), and the `dominant` colour everywhere else. `drift`
/// (a slow phase from the time, not the song's progress) shifts the spins and the twist.
static half4 artworkSwirlShader(
    float2 position, half4 color,
    float2 size, float time, float pulse, float drift, float saturation,
    texture2d<half> image,
    texture2d<half> reference,
    half4 dominant,
    device const half4 *accent, int accentCount
) {
    float unit = max(size.x, size.y);
    float2 center = size * 0.5;
    float t = time;
    drift *= 4.0;

    // A gentle twist about a slowly wandering point, mapping each output point back to its source.
    float2 twistCenter = center + unit * 0.18 * float2(sin(t * 0.021 + drift), cos(t * 0.017 - drift * 0.6));
    float radius = unit * 0.7;
    float angle = -1.4 + 0.4 * sin(drift);
    float2 q = position - twistCenter;
    float fromCenter = length(q);
    if (fromCenter < radius) {
        float ratio = (radius - fromCenter) / radius;
        q = rotate(q, ratio * ratio * angle);
    }
    q += twistCenter;

    // Apple's spins, in radians per second (0.003, 0.008, 0.006 and 0.004 per 30fps frame).
    float a0 = 0.09 * t + drift;
    float a1 = -0.24 * t - drift * 0.7;
    float a2 = -0.18 * t + drift * 0.5;
    float a3 = 0.12 * t - drift * 0.4;
    float2 c2 = center + unit * 0.25 * float2(cos(a2 * 0.75), sin(a2 * 0.75));
    float2 c3 = center + unit * 0.05 + unit * 0.25 * float2(cos(a3 * 0.75), sin(a3 * 0.75));

    float3 swirl = artwork(image, float2(0.5));
    swirl = layer(swirl, image, q, center, unit * 1.25, a0);
    swirl = layer(swirl, image, q, size / 2.5, unit * 0.8, a1);
    swirl = layer(swirl, image, q, c2, unit * 0.5, a2);
    swirl = layer(swirl, image, q, c3, unit * 0.25, a3);

    // One layer, recoloured: the parts of the swirl closest to an accent colour (by the reference
    // pixel) take that accent, at most 60%,, and the rest the dominant colour, lit and
    // shaded by the swirl. Accents are separate blobs no longer: those read as a second layer
    // however soft they were.
    float3 main = float3(dominant.rgb);
    constexpr sampler nearest(filter::nearest);
    float3 referenceColor = float3(reference.sample(nearest, float2(0.25, 0.5)).rgb);
    float3 medianColor = float3(reference.sample(nearest, float2(0.75, 0.5)).rgb);
    float threshold = 1e3;
    float nearestDistance = 1e3;
    float3 accentColor = float3(accent[0].rgb);
    int accents = max(accentCount, 1);
    for (int j = 0; j < accents; j++) {
        float3 candidate = float3(accent[j].rgb);
        threshold = min(threshold, distance(referenceColor, candidate));
        float d = distance(swirl, candidate);
        if (d < nearestDistance) {
            nearestDistance = d;
            accentColor = candidate;
        }
    }
    // A little more accent on the beat.
    threshold += 0.03 * pulse;
    // At most 60%, so even an accent's middle keeps much of the colour around it.
    float accentWeight = (1.0 - smoothstep(threshold - 0.16, threshold + 0.16, nearestDistance)) * 0.6;

    float luma = dot(swirl, float3(0.2125, 0.7154, 0.0721));
    float3 saturated = clamp(mix(float3(luma), swirl, 2.0), 0.0, 1.0);
    // Shaded around the artwork's median brightness, so the swirl is as often lighter as darker
    // than the dominant colour (around the dominant's own brightness, a bright backdrop darkened it all).
    float shade = luma / max(dot(medianColor, float3(0.2125, 0.7154, 0.0721)), 0.05);
    // A wide range of light and shade, amplified so even pale, flat artwork has depth.
    float3 tinted = clamp(main * mix(0.5, 1.5, smoothstep(-0.2, 1.2, (shade - 1.0) * 2.0 + 0.5)), 0.0, 1.0);
    // A little more vivid, so a muted backdrop colour still reads as its hue once the scrim darkens it.
    tinted = clamp(mix(float3(dot(tinted, float3(0.2125, 0.7154, 0.0721))), tinted, 1.8), 0.0, 1.0);
    float3 base = mix(saturated, tinted, 0.75);
    float3 accentTone = mix(accentColor, saturated, 0.35);
    float3 rgb = mix(base, accentTone, accentWeight);

    // The scrim's extra saturation (`saturation`) and the beat's, and a touch of brightness on the
    // beat: here rather than as SwiftUI filters, which cost full-screen passes every frame.
    float finalLuma = dot(rgb, float3(0.2125, 0.7154, 0.0721));
    rgb = clamp(mix(float3(finalLuma), rgb, saturation + 0.3 * pulse) + 0.01 * pulse, 0.0, 1.0);

    // Dither, so the smooth gradient doesn't band.
    rgb += (hash(position + fract(t)) - 0.5) / 255.0;
    return half4(half3(rgb), 1.0h);
}

/// `artworkSwirl` for `ShaderCanvas`, which binds its inputs in this layout.
fragment half4 artworkSwirlFragment(
    float4 position [[position]],
    constant float4 &geometry [[buffer(0)]],
    constant float4 &parameters [[buffer(1)]],
    constant float4 &dominant [[buffer(2)]],
    device const half4 *accent [[buffer(3)]],
    constant int &accentCount [[buffer(4)]],
    texture2d<half> image [[texture(0)]],
    texture2d<half> reference [[texture(1)]]
) {
    return artworkSwirlShader(
        position.xy * geometry.zw, half4(0.0h), geometry.xy,
        parameters.x, parameters.y, parameters.z, parameters.w,
        image, reference, half4(dominant), accent, accentCount
    );
}
