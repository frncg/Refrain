#include <metal_stdlib>
using namespace metal;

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

    /// `base` with its hue turned by `turn` radians, at lightness `lightness` and chroma at least
    /// `chroma`: a vivid colour in the same family, for one dot.
    /// SwiftUI hands shaders gamma-encoded sRGB; OKLab works from linear light.
    float3 decode(float3 c) {
        c = clamp(c, 0.0, 1.0);
        return select(pow((c + 0.055) / 1.055, float3(2.4)), c / 12.92, c <= 0.04045);
    }

    float3 encode(float3 c) {
        c = clamp(c, 0.0, 1.0);
        return select(1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, c * 12.92, c <= 0.0031308);
    }

    /// The colour with OKLab `lab`'s hue turned by `turn` radians, at `lightness` and chroma at
    /// least `chroma`: a vivid colour in the same family.
    float3 shifted(float3 lab, float turn, float lightness, float chroma) {
        float hue = atan2(lab.z, lab.y) + turn;
        float c = max(length(lab.yz) * 1.3, chroma);
        return encode(fromOKLab(float3(lightness, c * cos(hue), c * sin(hue))));
    }
}

/// Floating dots after iOS 7's wallpaper: the `dominant` colour from light at the top to dark at
/// the bottom, with three layers of soft, glowing dots drifting right to left. Nearer layers are
/// bigger, brighter, sharper and faster, for parallax. Each dot is a lighter, more vivid shade of
/// the same hue, and adds light with a bright core and a soft halo, so it looks luminous rather than a translucent
/// white overlay. Each breathes in size on its own rhythm and swells a little on the beat (`pulse`).
static half4 floatingDotsShader(
    float2 position, half4 color,
    float2 size, float time, float pulse,
    half4 dominant
) {
    float2 p = position / size.y;
    float aspect = size.x / size.y;
    float y = position.y / size.y;
    float t = time;
    // 1.5× the chroma, in OKLab: an RGB saturation clipped rose's red and slid it toward yellow.
    // Converted once per pixel; each nearby dot's colour is made from it.
    float3 mainLab = toOKLab(decode(float3(dominant.rgb)));
    mainLab.yz *= 1.5;

    // The main colour only, light at the top to dark at the bottom (less chroma there, so a
    // vivid colour doesn't clip).
    float3 lightLab = float3(0.64, mainLab.yz);
    float3 darkLab = float3(0.3, mainLab.yz * 0.75);
    float3 rgb = encode(fromOKLab(mix(lightLab, darkLab, smoothstep(-0.1, 1.1, y))));

    // A dot may be up to this far off either side, so it drifts in and out of view whole.
    float margin = 0.25;
    float span = aspect + 2.0 * margin;
    for (int l = 0; l < 3; l++) {
        float layer = float(l);
        float near = layer / 2.0;
        float speed = 0.012 + 0.018 * layer;
        for (int j = 0; j < 12; j++) {
            float2 seed = float2(float(j), layer * 17.0);
            float a = hash(seed), b = hash(seed + 1.7), c = hash(seed + 3.1), e = hash(seed + 5.3);
            float2 center = float2(
                fract(a - t * speed / span) * span - margin,
                b * 1.1 - 0.05 + 0.02 * sin(t * 0.15 + c * 6.28)
            );
            float breathe = 1.0 + 0.07 * sin(t * (0.4 + 0.5 * e) + c * 6.28);
            float r = (0.03 + 0.035 * e) * (0.6 + 0.6 * near) * breathe * (1.0 + 0.06 * pulse);
            float distance = length(p - center);
            // Past 2.2 radii even the halo is under 0.5%: skip the dot before any colour work.
            if (distance > r * 2.2) continue;
            // Far dots are out of focus: softer edges.
            float soft = r * (0.35 - 0.25 * near);
            float disc = 1.0 - smoothstep(r - soft, r + soft * 0.4, distance);
            // The background's hue, lighter and more vivid the nearer it is. Turning the hue
            // (even ±20°) gave blue and yellow dots on rose.
            float3 tone = shifted(mainLab, 0.0, 0.72 + 0.12 * near + 0.05 * e, 0.11 + 0.05 * near);
            float alpha = (0.35 + 0.35 * near) * (0.6 + 0.4 * a);
            // A luminous core that brightens toward the middle, a faint rim, and a soft halo.
            float core = 1.0 - smoothstep(0.0, r, distance);
            float rim = exp(-pow((distance - r * 0.9) / (r * 0.07), 2.0)) * 0.1;
            float halo = exp(-pow(max(distance - r, 0.0) / (r * 0.6), 2.0)) * 0.18;
            rgb = mix(rgb, tone, disc * alpha * 0.6);
            rgb += tone * (disc * (0.25 + 0.2 * core) + rim + halo) * alpha;
        }
    }

    // The beat's saturation and brightness, here rather than as SwiftUI filters.
    float luma = dot(rgb, float3(0.2125, 0.7154, 0.0721));
    rgb = clamp(mix(float3(luma), rgb, 1.0 + 0.3 * pulse) + 0.01 * pulse, 0.0, 1.0);
    rgb += (hash(position + fract(t)) - 0.5) / 255.0;
    return half4(half3(rgb), 1.0h);
}

/// `floatingDots` for `ShaderCanvas`, which binds its inputs in this layout.
fragment half4 floatingDotsFragment(
    float4 position [[position]],
    constant float4 &geometry [[buffer(0)]],
    constant float4 &parameters [[buffer(1)]],
    constant float4 &dominant [[buffer(2)]]
) {
    return floatingDotsShader(position.xy * geometry.zw, half4(0.0h), geometry.xy, parameters.x, parameters.y, half4(dominant));
}
