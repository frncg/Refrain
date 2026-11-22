#include <metal_stdlib>
using namespace metal;

namespace {
    float hash(float2 p) {
        return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
    }

    float hash1(float n) {
        return fract(sin(n * 91.3458) * 47453.5453);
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

    /// Linear light: OKLab `lab`'s hue turned by `turn` radians, at `lightness` and chroma at least `chroma`.
    float3 tone(float3 lab, float turn, float lightness, float chroma) {
        float hue = atan2(lab.z, lab.y) + turn;
        float c = max(length(lab.yz) * 1.3, chroma);
        return max(fromOKLab(float3(lightness, c * cos(hue), c * sin(hue))), 0.0);
    }

    constant int streamCount = 9;
}

/// Glowing streams of light flowing out of a wandering point, after the Mac OS X Flurry screensaver,
/// in the `dominant` colour's family on a near-black shade of it. Each stream is a curve in polar
/// coordinates around the point, its angle bending with distance and rippling over time, so the
/// distance to it is worked out directly rather than by tracing it. Streams widen, soften and fade
/// as they go out; where they meet at the point they add up to white. On the beat (`pulse`) the
/// streams brighten and thicken. Works in linear light.
static half4 flurryShader(
    float2 position, half4 color,
    float2 size, float time, float pulse,
    half4 dominant
) {
    float2 p = position / size.y;
    float aspect = size.x / size.y;
    float t = time;

    float3 mainLab = toOKLab(decode(float3(dominant.rgb)));
    // Near black, faintly the main colour, lighter toward the middle.
    float3 rgb = max(fromOKLab(float3(0.13, mainLab.yz * 0.5)), 0.0);
    rgb *= 1.0 - 0.45 * smoothstep(0.2, 1.0, length((p - float2(aspect * 0.5, 0.5)) / float2(aspect, 1.0)) * 1.6);

    // The point wanders around the middle of the view.
    float2 center = float2(
        aspect * (0.5 + 0.16 * sin(t * 0.035) + 0.05 * sin(t * 0.095)),
        0.5 + 0.14 * sin(t * 0.041 + 1.3) + 0.04 * cos(t * 0.115)
    );
    float2 d = p - center;
    float r = length(d);
    float angle = atan2(d.y, d.x);

    // On the beat the streams thicken as well as brighten.
    float thicken = 1.0 + 0.6 * pulse;

    for (int i = 0; i < streamCount; i++) {
        float n = float(i);
        float a = hash1(n + 0.3), b = hash1(n + 7.1), c = hash1(n + 13.7), e = hash1(n + 21.9);
        // Its angle at the point turns slowly, either way; it bends with distance and ripples.
        float base = a * 6.2832 + t * (0.05 + 0.06 * b) * (c < 0.5 ? -1.0 : 1.0) + 0.3 * sin(t * 0.05 + e * 6.2832);
        float bend = 1.1 * sin(t * (0.06 + 0.05 * c) + b * 6.2832);
        float rippleSpeed = 0.45 + 0.3 * e;
        float ripplePhase = 2.6 * r - t * rippleSpeed + a * 6.2832;
        float ripple = 0.22 * sin(ripplePhase) * min(r * 2.0, 1.0);
        float streamAngle = base + bend * r + ripple;
        // The angle's change with distance, to turn the angular gap into a distance across the stream.
        float slope = bend + 0.22 * 2.6 * cos(ripplePhase) * min(r * 2.0, 1.0);
        float gap = angle - streamAngle;
        gap -= 6.2832 * floor(gap / 6.2832 + 0.5);
        float across = r * abs(gap) / sqrt(1.0 + r * r * slope * slope);

        float reach = 0.55 + 0.6 * b;
        float fade = exp(-pow(r / reach, 2.0));
        float core = (0.0022 + 0.013 * r) * thicken;
        float glow = (0.019 + 0.1 * r) * thicken;
        float light = exp(-pow(across / core, 2.0)) * 0.9 + exp(-pow(across / glow, 2.0)) * 0.3;
        light *= fade * (0.65 + 0.35 * c) * (1.0 + 0.6 * pulse);
        // The main colour's family, each stream turned up to 25° either way and drifting along its length.
        float3 streamColor = tone(mainLab, (a - 0.5) * 0.87 + 0.35 * r * (e - 0.5), 0.72 + 0.1 * c, 0.13);
        rgb += streamColor * light;
    }

    // The bright point where the streams meet.
    float3 white = mix(tone(mainLab, 0.0, 0.9, 0.05), float3(1.0), 0.6);
    rgb += white * (exp(-r * r / 0.0004) * 1.4 + exp(-r * r / 0.006) * 0.35) * (1.0 + 0.5 * pulse);

    // Soft highlights rather than clipping, so overlapping streams brighten toward white.
    rgb = 1.0 - exp(-rgb * 1.15);
    rgb = encode(rgb);
    rgb += (hash(position + fract(t)) - 0.5) / 255.0;
    return half4(half3(rgb), 1.0h);
}

/// `flurry` for `ShaderCanvas`, which binds its inputs in this layout.
fragment half4 flurryFragment(
    float4 position [[position]],
    constant float4 &geometry [[buffer(0)]],
    constant float4 &parameters [[buffer(1)]],
    constant float4 &dominant [[buffer(2)]]
) {
    return flurryShader(position.xy * geometry.zw, half4(0.0h), geometry.xy, parameters.x, parameters.y, half4(dominant));
}
