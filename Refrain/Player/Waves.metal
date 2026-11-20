#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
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

    /// `c` with its OKLab chroma scaled by `factor`, keeping its hue and lightness.
    float3 vivid(float3 c, float factor) {
        float3 lab = toOKLab(decode(c));
        lab.yz *= factor;
        return encode(fromOKLab(lab));
    }

    /// A wave front's height (0 at the top, 1 at the bottom) at `x`, in units of the view's height.
    /// Most of it travels right to left; one slower component travels the other way, so the shape
    /// keeps changing instead of sliding along.
    float crest(float x, float t, float i, float drift) {
        float base = 0.6 + 0.07 * i;
        return base
            + 0.055 * sin(x * (1.2 + 0.25 * i) + t * (0.22 + 0.05 * i) + i * 2.1 + drift)
            + 0.025 * sin(x * (2.6 - 0.3 * i) - t * (0.13 + 0.03 * i) + i * 4.7)
            + 0.035 * sin(x * 0.55 + t * 0.09 + i) * sin(t * 0.05 + i * 1.3);
    }
}

/// Waves after the PSP and PS3 menus: a gradient from the `dominant` colour, deep at the top and
/// light at the bottom, with three soft wave fronts flowing across it. Each lightens what's below it
/// and has a thin glowing crest, which brightens a little on the beat (`pulse`). `progress` (0–1
/// through the song) shifts the waves' phases, so the song's parts differ.
[[ stitchable ]] half4 waves(
    float2 position, half4 color,
    float2 size, float time, float pulse, float progress,
    half4 dominant
) {
    float2 uv = position / size;
    float x = position.x / size.y;
    float t = time;
    float drift = progress * 3.0;
    float3 main = float3(dominant.rgb);
    // More vivid than the artwork's own colour, as the menus' backgrounds were (in OKLab, so the
    // hue holds).
    main = vivid(main, 1.6);
    float3 light = mix(main, float3(1.0), 0.5);

    // Deep at the top left, lighter toward the bottom right.
    float3 rgb = mix(main * 0.35, main * 1.05, smoothstep(0.0, 1.0, uv.y * 0.8 + uv.x * 0.2));

    for (int j = 0; j < 3; j++) {
        float i = float(j);
        float d = uv.y - crest(x, t, i, drift);
        // A broad body of water below the crest, lightest just under it and fading with depth.
        float below = smoothstep(-0.004, 0.03, d) * (0.55 + 0.45 * exp(-d * 4.0));
        rgb = mix(rgb, light, below * (0.3 - 0.06 * i));
        // A soft bright crest, its glow spreading mostly downward.
        float line = exp(-pow(d / 0.006, 2.0));
        float glow = exp(-pow(d / (d > 0.0 ? 0.07 : 0.02), 2.0));
        rgb += light * (line * (0.25 - 0.05 * i) + glow * 0.12) * (1.0 + 0.5 * pulse);
    }

    // The beat's saturation and brightness, here rather than as SwiftUI filters.
    float luma = dot(rgb, float3(0.2125, 0.7154, 0.0721));
    rgb = clamp(mix(float3(luma), rgb, 1.0 + 0.3 * pulse) + 0.01 * pulse, 0.0, 1.0);
    rgb += (hash(position + fract(t)) - 0.5) / 255.0;
    return half4(half3(rgb), 1.0h);
}
