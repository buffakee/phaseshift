// Puck's CRT tube: the docked terminal as seen through the curved glass of an old
// monitor. Umbriel runs it over the terminal window only; the window is still an
// ordinary terminal (typing, selection and focus are untouched). The terminal's own
// colours are kept.
//
// What it does, in order:
//   - bends the picture like a bulging tube (the corners go dark; Puck's monitor case
//     covers the edge of the glass)
//   - pixel transparency, as in handheld-console emulator filters: the lit pixels are
//     slightly see-through, over a backing of fine glass grain, and cast a soft shadow
//     on it; the dark background is the backing itself, in the terminal's own colour
//   - adds a soft glow round bright text (a few nearby samples, averaged)
//   - draws scanlines and a faint shadow mask of vertical stripes
//   - darkens towards the edges of the glass
// No animation: it reads no clock, so it costs nothing while the terminal is still.

const float CURVE = 0.10;          // how much the glass bulges
const float GLOW = 0.45;           // how strongly bright text glows
const float GLOW_RADIUS = 2.2;     // in logical pixels
const float SCANLINE = 0.30;       // how dark the gaps between scanlines are
const float SCAN_PERIOD = 3.0;     // logical pixels from one scanline to the next
const float MASK = 0.10;           // strength of the vertical stripes
const float VIGNETTE = 0.35;       // edge darkening
const float SEE_THROUGH = 0.22;    // how much of the backing shows through a lit pixel
const float GRAIN = 0.045;         // how rough the glass backing is
const float SHADOW = 0.55;         // how dark a lit pixel's shadow on the backing is
const vec2 SHADOW_OFFSET = vec2(1.5, 1.5);   // logical pixels, down and right

vec2 bend(vec2 uv) {
  vec2 c = uv - 0.5;
  return 0.5 + c * (1.0 + CURVE * dot(c, c) * 4.0) / (1.0 + CURVE);
}

vec3 fetch(vec2 uv) {
  return umbriel_sample(clamp(uv, vec2(0.0), vec2(1.0))).rgb;
}

// How lit a colour is, from the dark background (0) to bright text (1), whatever its hue.
float lit(vec3 c) {
  return smoothstep(0.22, 0.55, max(c.r, max(c.g, c.b)));
}

// The same small roughness for each logical pixel every time it is drawn.
float grain(vec2 cell) {
  return fract(sin(dot(cell, vec2(12.9898, 78.233))) * 43758.5453) - 0.5;
}

vec4 window(vec2 uv) {
  vec2 p = bend(uv);
  // Outside the glass: black, with a soft edge.
  vec2 edge = smoothstep(vec2(0.0), vec2(0.008), p) * smoothstep(vec2(0.0), vec2(0.008), 1.0 - p);
  float inside = edge.x * edge.y;

  vec2 px = 1.0 / umbriel_size;
  vec3 here = fetch(p);
  float cover = lit(here);

  // The backing: the background's own colour (the darker of here and a little way
  // off, so text does not lighten it), fine grain, and the shadow of lit pixels.
  vec3 ground = min(here, fetch(p + vec2(4.0, 0.0) * px));
  ground = mix(ground, min(ground, fetch(p - vec2(4.0, 0.0) * px)), cover);
  ground *= 1.0 + GRAIN * 2.0 * grain(floor(p * umbriel_size));
  ground *= 1.0 - SHADOW * lit(fetch(p - SHADOW_OFFSET * px)) * (1.0 - cover);

  // Lit pixels let a little of the backing through; the background is the backing.
  vec3 colour = mix(ground, here, cover * (1.0 - SEE_THROUGH));

  // Glow: eight samples round the point, kept only where they are bright.
  vec2 r = GLOW_RADIUS * px;
  vec3 halo = fetch(p + vec2(r.x, 0.0)) + fetch(p - vec2(r.x, 0.0))
            + fetch(p + vec2(0.0, r.y)) + fetch(p - vec2(0.0, r.y))
            + fetch(p + r) + fetch(p - r)
            + fetch(p + vec2(r.x, -r.y)) + fetch(p + vec2(-r.x, r.y));
  halo /= 8.0;
  colour += GLOW * halo * halo * 1.4;

  // Scanlines (one every SCAN_PERIOD logical pixels, following the bent glass) and
  // the shadow mask (stripes one logical pixel wide).
  float line = 0.5 + 0.5 * cos(6.2831853 * p.y * umbriel_size.y / SCAN_PERIOD);
  colour *= 1.0 - SCANLINE * (1.0 - line);
  float stripe = mod(floor(uv.x * umbriel_size.x), 3.0);
  colour *= 1.0 - MASK + MASK * (stripe == 1.0 ? 1.0 : 0.55);

  // Edge darkening, then a touch brighter overall to make up for the lines.
  vec2 v = p * (1.0 - p);
  colour *= mix(1.0, pow(16.0 * v.x * v.y, 0.25), VIGNETTE);
  colour *= 1.15;

  return vec4(colour * inside, inside);
}
