//
//  Effects.metal
//  Shinkansleep — Animations/Shaders
//
//  SwiftUI shader effects used through `ShaderLibrary` (see ShaderEffects.swift).
//  Signatures follow SwiftUI's stitchable conventions:
//    distortion: float2 f(float2 position, ...)
//    color:      half4  f(float2 position, half4 color, ...)
//    layer:      half4  f(float2 position, SwiftUI::Layer layer, ...)
//  `bounds` is the view's bounding rect (Shader.Argument.boundingRect): x, y, width, height.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Cheap deterministic hash in 0..<1.
static float shk_hash(float n) {
    return fract(sin(n * 12.9898) * 43758.5453);
}

static float shk_hash2(float2 p) {
    return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
}

// MARK: - Heat shimmer (distortion)

/// Wavy air above a hot ground: horizontal ripples that are strongest near the bottom.
/// Max offset is about 2.5 * intensity points horizontally, 1 * intensity vertically.
[[ stitchable ]] float2 heatShimmer(float2 position, float time, float intensity, float4 bounds) {
    float height = max(bounds.w, 1.0);
    float y = clamp((position.y - bounds.y) / height, 0.0, 1.0);
    float falloff = mix(0.2, 1.0, y * y);
    float dx = sin(position.y * 0.085 + time * 3.1) * 1.6
             + sin(position.y * 0.23 - time * 4.7) * 0.9;
    float dy = cos(position.x * 0.045 + time * 2.3) * 1.0;
    return position + float2(dx, dy) * intensity * falloff;
}

// MARK: - Rain on glass (layer)

/// Rain trickling down a window: thin streaks that refract what is behind them,
/// plus small beaded droplets. Samples at most ~14 * intensity points away.
[[ stitchable ]] half4 rainOnGlass(float2 position, SwiftUI::Layer layer, float time, float intensity, float4 bounds) {
    float2 size = max(bounds.zw, float2(1.0));
    float2 uv = (position - bounds.xy) / size;

    // Streaks: vertical lanes, each with a head that slides down at its own speed.
    float lanes = max(floor(size.x / 14.0), 8.0);
    float lane = floor(uv.x * lanes);
    float r = shk_hash(lane);
    float speed = 0.12 + r * 0.25;
    float head = fract(time * speed + r * 7.31);
    float trailLength = 0.08 + 0.22 * shk_hash(lane + 17.0);
    float behind = head - uv.y;
    float trail = (behind > 0.0 && behind < trailLength) ? (1.0 - behind / trailLength) : 0.0;
    float xIn = fract(uv.x * lanes) - 0.5;
    float laneWidth = 0.06 + 0.06 * r;
    float streak = trail * (1.0 - smoothstep(0.0, laneWidth, abs(xIn))) * step(0.45, shk_hash(lane + 3.0));

    // Droplets: one possible bead per cell, appearing and fading slowly.
    float2 cells = float2(max(floor(size.x / 22.0), 6.0), max(floor(size.y / 22.0), 10.0));
    float2 cell = floor(uv * cells);
    float2 local = fract(uv * cells) - 0.5;
    float seed = shk_hash2(cell);
    float2 center = (float2(shk_hash2(cell + 4.1), shk_hash2(cell + 9.7)) - 0.5) * 0.5;
    float life = 0.5 + 0.5 * sin(time * (0.3 + seed) + seed * 6.283);
    float radius = 0.12 + 0.12 * seed;
    float2 d = local - center;
    float bead = (1.0 - smoothstep(radius * 0.4, radius, length(d))) * step(0.55, seed) * life;

    float amount = clamp(streak + bead, 0.0, 1.0) * intensity;
    float2 offset = (float2(-xIn * 10.0, -4.0) * streak + (-d) * 14.0 * bead) * intensity;
    half4 color = layer.sample(position + offset);
    // A cool highlight where the water catches the light.
    color.rgb += half3(0.85, 0.92, 1.0) * half(amount * 0.12) * color.a;
    return color;
}

// MARK: - Speed lines (layer)

/// Horizontal motion smear with bright streaks, for the air behind a passing train.
/// `direction` is +1 (moving right) or -1 (moving left). Samples up to 24 * intensity
/// points along x.
[[ stitchable ]] half4 speedLines(float2 position, SwiftUI::Layer layer, float time, float intensity, float direction, float4 bounds) {
    float2 size = max(bounds.zw, float2(1.0));
    float2 uv = (position - bounds.xy) / size;

    float band = floor(uv.y * 70.0);
    float r = shk_hash(band);
    float isStreak = step(0.55, r);
    float flow = fract(uv.x * (0.6 + r) - direction * time * (1.2 + 2.0 * r) + r * 5.0);
    float streak = isStreak * smoothstep(0.0, 0.7, flow) * (1.0 - smoothstep(0.7, 1.0, flow));

    float reach = intensity * (6.0 + 18.0 * isStreak);
    half4 sum = half4(0.0);
    for (int i = 0; i < 6; i++) {
        float t = float(i) / 5.0;
        sum += layer.sample(position - float2(direction * reach * t, 0.0));
    }
    half4 color = sum / 6.0h;
    color.rgb += half3(1.0) * half(streak * 0.22 * intensity) * color.a;
    return color;
}

// MARK: - Glow pulse (color)

/// A soft, breathing brightening toward `glow`, strongest in the middle of the view.
[[ stitchable ]] half4 glowPulse(float2 position, half4 color, float time, float intensity, half4 glow, float4 bounds) {
    float2 size = max(bounds.zw, float2(1.0));
    float2 uv = (position - bounds.xy) / size - 0.5;
    float r = length(uv) * 2.0;
    float pulse = 0.5 + 0.5 * sin(time * 2.4);
    float amount = clamp(intensity * pulse * (1.0 - smoothstep(0.0, 1.3, r)) * 0.55, 0.0, 1.0);
    half3 lit = mix(color.rgb, glow.rgb * color.a, half(amount));
    return half4(lit, color.a);
}
