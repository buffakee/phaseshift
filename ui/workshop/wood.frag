#version 440
// The Workshop desk: dark walnut planks, drawn rather than photographed, so the
// grain stays sharp on any screen and never repeats. WoodDesk.qml draws this once into
// a texture (it changes only when the screen size does).
//
// Compiled with Qt's shader tool; after changing this file run:
//   /usr/lib64/qt6/bin/qsb --qt6 -o ui/workshop/wood.frag.qsb ui/workshop/wood.frag

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;          // the desk in pixels
    float seed;         // a different desk for a different number
};

// --- Noise ----------------------------------------------------------------------------
float hash(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}
float noise(vec2 p) {
    vec2 i = floor(p), f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x),
               mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}
float fbm(vec2 p) {
    float v = 0.0, a = 0.5;
    for (int i = 0; i < 5; ++i) { v += a * noise(p); p = p * 2.03 + 17.0; a *= 0.5; }
    return v;
}

void main() {
    // Desk units: the same number of planks on any screen (1080 units high).
    float unit = size.y / 1080.0;
    vec2 px = qt_TexCoord0 * size;
    vec2 p = px / unit;

    // Planks run left to right; each row's joints are staggered.
    float plankH = 180.0;
    float row = floor(p.y / plankH);
    float rowSeed = hash(vec2(row, seed));
    float plankL = 1500.0 + 500.0 * rowSeed;
    float shifted = p.x + rowSeed * plankL;
    float column = floor(shifted / plankL);
    float plank = hash(vec2(row * 7.0 + column, seed + 3.0));
    vec2 local = vec2(fract(shifted / plankL) * plankL, p.y - row * plankH);

    // Growth rings: distance from a log's centre below or above the plank, bent by noise,
    // so the figure sweeps in long arches like flat-sawn timber.
    vec2 q = local + vec2(plank * 900.0, 0.0);
    float bend = fbm(vec2(q.x * 0.0016, q.y * 0.010 + plank * 9.0)) * 70.0;
    float centre = (plank - 0.5) * 900.0;
    float r = length(vec2((q.y - centre) * 1.0 + bend, q.x * 0.035));
    float rings = fract(r / (16.0 + 10.0 * plank));
    rings = smoothstep(0.0, 0.18, rings) * (1.0 - smoothstep(0.55, 1.0, rings));

    // Fine fibres along the plank, and darker streaks.
    float fibres = fbm(vec2(q.x * 0.004, q.y * 0.55));
    float streak = fbm(vec2(q.x * 0.0009, q.y * 0.035 + plank * 4.0));

    vec3 light = vec3(0.475, 0.300, 0.185);
    vec3 dark = vec3(0.255, 0.150, 0.088);
    vec3 deep = vec3(0.165, 0.094, 0.055);
    vec3 wood = mix(dark, light, 0.30 + 0.55 * rings * (0.6 + 0.4 * fibres));
    wood = mix(wood, deep, smoothstep(0.55, 0.85, streak) * 0.55);
    wood *= 0.86 + 0.26 * fibres;
    // Each plank a slightly different board.
    wood *= 0.90 + 0.18 * plank;
    wood = mix(wood, wood * vec3(1.06, 0.98, 0.90), plank);

    // Seams: a dark gap with a faint lit edge below it, between rows and at the joints.
    float edgeY = min(local.y, plankH - local.y);
    float edgeX = min(local.x, plankL - local.x);
    float seam = 1.0 - smoothstep(0.0, 1.6, edgeY) * smoothstep(0.0, 1.6, edgeX);
    wood *= 1.0 - 0.65 * seam;
    float lip = smoothstep(1.6, 2.6, local.y) * (1.0 - smoothstep(2.6, 5.0, local.y));
    wood *= 1.0 + 0.10 * lip;

    // A desk lamp above the upper middle, a soft fall-off to the corners and a broad
    // varnish sheen.
    vec2 uv = qt_TexCoord0;
    vec2 lamp = vec2(0.46, 0.18);
    float d = length((uv - lamp) * vec2(size.x / size.y, 1.0));
    float lit = 1.12 - 0.55 * smoothstep(0.0, 1.25, d);
    float sheen = 0.07 * exp(-pow(d * 2.2, 2.0));
    vec3 colour = wood * lit + sheen * vec3(1.0, 0.86, 0.66);

    // A little film grain so large dark areas do not band.
    colour += (hash(px + seed) - 0.5) / 255.0;
    fragColor = vec4(clamp(colour, 0.0, 1.0), 1.0) * qt_Opacity;
}
