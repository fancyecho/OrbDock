#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Water ripple for the Dock's lake reflection.
///
/// Shifts each row of the reflection sideways along a sine wave. The swing grows with distance
/// from the waterline (`position.y` / `depth`), so the reflection stays crisp where it meets the
/// icon and breaks up further out, the way a lake does. Animating `phase` sends the waves outward.
[[ stitchable ]] float2 lakeRipple(float2 position, float depth, float amplitude, float wavelength, float phase) {
    float distance = clamp(position.y / max(depth, 1.0), 0.0, 1.0);
    float swing = sin(position.y / wavelength * 6.2831853 + phase) * amplitude * (0.25 + distance);
    return float2(position.x + swing, position.y);
}
