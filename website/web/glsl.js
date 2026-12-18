// Shader pieces shared by the hero's materials.

// Midas's gold, the same ramp as Gold.stops in the app (Sources/Midas/Gold.swift):
// shadow, highlight, a darker band, a second softer highlight.
export const GOLD = /* glsl */ `
vec3 goldRamp(float t) {
  vec3 c = vec3(0.47, 0.35, 0.15);
  c = mix(c, vec3(0.79, 0.63, 0.32), smoothstep(0.00, 0.20, t));
  c = mix(c, vec3(1.00, 0.95, 0.78), smoothstep(0.20, 0.40, t));
  c = mix(c, vec3(0.82, 0.66, 0.34), smoothstep(0.40, 0.54, t));
  c = mix(c, vec3(0.55, 0.42, 0.19), smoothstep(0.54, 0.74, t));
  c = mix(c, vec3(0.93, 0.82, 0.54), smoothstep(0.74, 0.90, t));
  c = mix(c, vec3(0.74, 0.58, 0.28), smoothstep(0.90, 1.00, t));
  return c;
}
// Runs up and down the ramp as x grows, so it can slide across a surface without a seam.
vec3 sheen(float x) { return goldRamp(abs(fract(x) * 2.0 - 1.0)); }
const vec3 goldDeep = vec3(0.43, 0.32, 0.14);
const vec3 goldBase = vec3(0.80, 0.64, 0.33);
const vec3 goldShine = vec3(1.0, 0.96, 0.82);
`;

export const NOISE = /* glsl */ `
float hash(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}
float noise(vec2 p) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  vec2 u = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), u.x),
             mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x), u.y);
}
float fbm(vec2 p) {
  float v = 0.0;
  float a = 0.5;
  for (int i = 0; i < 3; i++) {
    v += a * noise(p);
    p = p * 2.03 + vec2(17.0, 9.0);
    a *= 0.5;
  }
  return v;
}
// 8x8 ordered-dither threshold for a cell, strictly inside (0, 1).
float bayer2(vec2 c) {
  float x = mod(c.x, 2.0);
  float y = mod(c.y, 2.0);
  return 2.0 * x + 3.0 * y - 4.0 * x * y;
}
float bayer8(vec2 c) {
  return (16.0 * bayer2(c) + 4.0 * bayer2(floor(c / 2.0)) + bayer2(floor(c / 4.0)) + 0.5) / 64.0;
}
`;

export const VERTEX = /* glsl */ `
varying vec2 vUv;
void main() {
  vUv = uv;
  gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
}
`;

// The wordmark. Stone until the wave reaches it, gold behind the front. A blurred copy of the
// mask stands in for a height map, so the letters have a bevel that the fingertip lights.
// All lengths are in CSS pixels of the hero, y down.
export const LOGO_FRAGMENT = /* glsl */ `
precision highp float;
uniform sampler2D uMask;
uniform sampler2D uSoft;
uniform vec2 uSoftTexel;
uniform vec2 uPlaneSize;
uniform vec2 uPlaneOrigin;
uniform vec2 uHero;
uniform vec2 uPointer;
uniform float uPointerOn;
uniform vec2 uOrigin;
uniform float uFront;
uniform float uBand;
uniform float uGild;
uniform float uGlow;
uniform float uTime;
uniform float uUnit;
varying vec2 vUv;
${GOLD}
${NOISE}
void main() {
  float mask = texture2D(uMask, vUv).a;
  vec4 soft = texture2D(uSoft, vUv);
  vec2 p = uPlaneOrigin + vec2(vUv.x, 1.0 - vUv.y) * uPlaneSize;

  float hl = texture2D(uSoft, vUv - vec2(uSoftTexel.x, 0.0)).r;
  float hr = texture2D(uSoft, vUv + vec2(uSoftTexel.x, 0.0)).r;
  float hd = texture2D(uSoft, vUv - vec2(0.0, uSoftTexel.y)).r;
  float hu = texture2D(uSoft, vUv + vec2(0.0, uSoftTexel.y)).r;
  vec3 n = normalize(vec3((hl - hr) * 5.0, (hd - hu) * 5.0, 1.0));

  vec2 toPointer = uPointer - p;
  vec3 lp = normalize(vec3(toPointer.x, -toPointer.y, 130.0 * uUnit));
  vec3 l0 = normalize(vec3(-0.45, 0.62, 0.64));
  float ndl = max(dot(n, l0), 0.0);
  float ndp = max(dot(n, lp), 0.0);
  float near = exp(-length(toPointer) / (70.0 * uUnit)) * uPointerOn;
  float spec = pow(max(reflect(-lp, n).z, 0.0), 16.0) * uPointerOn;

  // Unlit stone, warmed where the gold finger comes close.
  vec3 stone = vec3(0.158, 0.160, 0.166) * (0.4 + 1.05 * ndl);
  stone += vec3(0.36, 0.36, 0.37) * pow(ndl, 8.0);
  stone += goldBase * near * (0.25 + 0.75 * pow(ndp, 3.0));

  // One sheet of gold: the bands lie diagonally and slide with time and with the hand.
  float across = (p.x + 0.6 * p.y) / (uHero.x + 0.6 * uHero.y);
  float t = across * 2.2 + n.x * 0.16 - n.y * 0.2 + uTime * 0.02 + uPointer.x / uHero.x * 0.3 * uPointerOn;
  vec3 gold = sheen(t) * (0.5 + 0.75 * ndl);
  gold += goldShine * pow(ndl, 10.0) * 0.45;
  gold += goldShine * spec * 0.4;

  // The front turns cells to gold in dither order, as the app's lock-in wave does.
  float d = length(p - uOrigin);
  float inside = clamp((uFront - d) / uBand, 0.0, 1.0);
  vec2 cellId = floor(p / (3.0 * uUnit));
  float threshold = bayer8(cellId);
  float gilded = max(step(threshold, smoothstep(0.0, 0.6, inside)) * step(0.0005, inside), uGild);
  float edge = smoothstep(0.0, 0.08, inside) * (1.0 - smoothstep(0.08, 0.5, inside));
  float sparkle = step(0.8, hash(cellId + floor(uTime * 18.0)));

  vec3 color = mix(stone, gold, gilded);
  color = mix(color, mix(gold, goldShine, 0.3 + 0.6 * sparkle), clamp(edge * (0.25 + 0.7 * sparkle), 0.0, 0.95));

  // Premultiplied; the glow outside the letters is additive.
  vec3 glow = goldBase * soft.g * uGlow * 0.5;
  gl_FragColor = vec4(clamp(color, 0.0, 1.0) * mask + glow * (1.0 - mask), mask);
}
`;

// The wave across the stage, after Wave.swift: a circular front leaves the fingertip; behind
// it the stage is a 1-bit gold dither whose cells shrink and drop out in dither order.
export const WAVE_FRAGMENT = /* glsl */ `
precision highp float;
uniform vec2 uHero;
uniform vec2 uOrigin;
uniform float uFront;
uniform float uBand;
uniform float uTime;
uniform float uUnit;
uniform float uIntensity;
varying vec2 vUv;
${GOLD}
${NOISE}
void main() {
  vec2 p = vec2(vUv.x, 1.0 - vUv.y) * uHero;
  float d = length(p - uOrigin);
  float inside = clamp((uFront - d) / uBand, 0.0, 1.0);

  float cell = 3.0 * uUnit;
  vec2 cellId = floor(p / cell);
  float threshold = bayer8(cellId);

  float lit = step(threshold, 0.25 + 0.6 * fbm(cellId * 0.11 + uTime * 0.3));
  float across = (p.x + 0.6 * p.y) / (uHero.x + 0.6 * uHero.y);
  vec3 glow = sheen(across * 1.6 + inside * 0.55 + 0.1);
  vec3 ink = mix(goldDeep * 0.5, glow * 0.72, 0.85);
  vec3 light = mix(goldShine, glow, 0.25);
  vec3 color = mix(ink, light, lit);

  float edge = smoothstep(0.0, 0.08, inside) * (1.0 - smoothstep(0.08, 0.5, inside));
  float sparkle = step(0.8, hash(cellId + floor(uTime * 18.0)));
  color = mix(color, mix(glow, goldShine, 0.3 + 0.6 * sparkle), clamp(edge * (0.16 + 0.6 * sparkle), 0.0, 0.9));

  float gone = smoothstep(0.2, 1.0, inside);
  vec2 inCell = abs(fract(p / cell) - 0.5);
  float square = step(max(inCell.x, inCell.y), 0.5 * mix(1.0, 0.5, gone));
  float cover = step(gone, threshold) * square * smoothstep(0.0, 0.12, inside) * uIntensity;

  gl_FragColor = vec4(clamp(color, 0.0, 1.0) * cover, cover);
}
`;

// The hand: the texture is uploaded premultiplied, so its edges stay clean.
export const HAND_FRAGMENT = /* glsl */ `
precision highp float;
uniform sampler2D uMap;
uniform float uOpacity;
varying vec2 vUv;
void main() {
  gl_FragColor = texture2D(uMap, vUv) * uOpacity;
}
`;

export const DROP_VERTEX = /* glsl */ `
varying vec3 vNormal;
void main() {
  vNormal = normalize(normalMatrix * normal);
  gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
}
`;

// A bead of molten gold: the ramp wrapped over a sphere, with a hot spot and a dark rim.
export const DROP_FRAGMENT = /* glsl */ `
precision highp float;
varying vec3 vNormal;
${GOLD}
void main() {
  vec3 n = normalize(vNormal);
  vec3 color = goldRamp(0.08 + 0.5 * smoothstep(-1.0, 1.0, n.y * 0.9 - n.x * 0.35));
  color *= 0.45 + 0.55 * pow(max(n.z, 0.0), 0.6);
  color += goldShine * pow(max(dot(n, normalize(vec3(-0.45, 0.6, 0.66))), 0.0), 26.0);
  gl_FragColor = vec4(clamp(color, 0.0, 1.0), 1.0);
}
`;
