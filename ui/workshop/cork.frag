#version 440
// The bulletin board's cork: pressed granules of light and dark bark, drawn
// rather than photographed so it stays sharp at any size. CorkBoard.qml draws it into a
// texture once (it changes only when the board's size does).
//
// After changing this file run:
//   /usr/lib64/qt6/bin/qsb --qt6 -o ui/workshop/cork.frag.qsb ui/workshop/cork.frag

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;          // the cork in pixels
};

vec2 hash2(vec2 p) {
    p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)));
    return fract(sin(p) * 43758.5453);
}
float hash(vec2 p) { return fract(sin(dot(p, vec2(41.3, 289.1))) * 43758.5453); }
float noise(vec2 p) {
    vec2 i = floor(p), f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}
// Distance to the nearest granule's centre, and that granule's own random value.
vec2 granules(vec2 p) {
    vec2 cell = floor(p), f = fract(p);
    float best = 8.0, id = 0.0;
    for (int y = -1; y <= 1; ++y)
        for (int x = -1; x <= 1; ++x) {
            vec2 o = vec2(x, y);
            vec2 c = hash2(cell + o);
            float d = length(o + c - f);
            if (d < best) { best = d; id = hash(cell + o + 7.0); }
        }
    return vec2(best, id);
}

void main() {
    vec2 px = qt_TexCoord0 * size;
    // Two sizes of granule, the small ones filling between the big.
    vec2 big = granules(px / 7.0);
    vec2 small = granules(px / 2.6 + 40.0);
    vec3 light = vec3(0.80, 0.60, 0.38);
    vec3 mid = vec3(0.66, 0.46, 0.27);
    vec3 dark = vec3(0.42, 0.27, 0.15);
    vec3 cork = mix(mid, light, big.y);
    cork = mix(cork, dark, smoothstep(0.55, 0.95, big.x) * 0.55);       // gaps between granules
    cork = mix(cork, mix(dark, light, small.y), 0.35);
    cork *= 0.9 + 0.2 * noise(px / 60.0);                                 // broad patches
    // A few dark specks.
    cork = mix(cork, dark * 0.7, step(0.985, hash(floor(px / 2.0))) * 0.7);
    // The frame's shadow along the top and left edges.
    float edge = min(px.x, px.y);
    cork *= 0.72 + 0.28 * smoothstep(0.0, 18.0, edge);
    fragColor = vec4(cork, 1.0) * qt_Opacity;
}
