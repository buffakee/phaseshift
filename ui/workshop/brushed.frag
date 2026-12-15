#version 440
// Brushed aluminium, for the control panel's plate: fine streaks along its length,
// a soft band of light across it from the desk lamp. Drawn once into a texture.
//
// After changing this file run:
//   /usr/lib64/qt6/bin/qsb --qt6 -o ui/workshop/brushed.frag.qsb ui/workshop/brushed.frag

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;
};

float hash(vec2 p) { return fract(sin(dot(p, vec2(41.3, 289.1))) * 43758.5453); }
float noise(vec2 p) {
    vec2 i = floor(p), f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}

void main() {
    vec2 px = qt_TexCoord0 * size;
    // Streaks: noise stretched far along x.
    float streak = noise(vec2(px.x * 0.004, px.y * 1.3)) * 0.6 + noise(vec2(px.x * 0.02, px.y * 3.1)) * 0.4;
    float base = 0.60 + 0.10 * streak;
    // A broad band of light running diagonally, as brushed metal catches a lamp.
    vec2 uv = qt_TexCoord0;
    float band = exp(-pow((uv.x * 0.6 + uv.y - 0.55) * 2.6, 2.0));
    float shade = base + 0.16 * band - 0.08 * uv.y;
    vec3 metal = vec3(shade) * vec3(0.98, 0.99, 1.02);
    metal += (hash(px) - 0.5) / 128.0;
    fragColor = vec4(clamp(metal, 0.0, 1.0), 1.0) * qt_Opacity;
}
