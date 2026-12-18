// The stage: the wordmark, the hand that follows the pointer, and the wave a touch sends out.
//
// One WebGL canvas covers the hero. Its camera is set so that one unit at z = 0 is one CSS
// pixel, which lets the wordmark sit exactly over its <img> in the layout while the hand and
// the drops still tilt and fall in perspective.

import {
  CanvasTexture,
  DataTexture,
  LinearFilter,
  Mesh,
  PerspectiveCamera,
  PlaneGeometry,
  Scene,
  ShaderMaterial,
  SphereGeometry,
  TextureLoader,
  Vector2,
  WebGLRenderer,
} from "three";
import { DROP_FRAGMENT, DROP_VERTEX, HAND_FRAGMENT, LOGO_FRAGMENT, VERTEX, WAVE_FRAGMENT } from "./glsl.js";

// Room around the wordmark in its texture, as a share of its width, for the glow.
const PAD = 0.12;
const LOGO_RATIO = 143 / 412;
// The hand image, and where its gold fingertip is in it.
const HAND = { src: "assets/hand.webp", width: 770, height: 980, tipX: 64, tipY: 952 };
const WAVE_SECONDS = 1.8;
const FOV = 30;

const clamp = (value, low, high) => Math.min(high, Math.max(low, value));

// cubic-bezier(0.3, 0.1, 0.15, 1), the curve of the app's wave: it leaves with real speed
// and settles slowly.
function ease(t) {
  const x = clamp(t, 0, 1);
  const curve = (u, a, b) => 3 * (1 - u) * (1 - u) * u * a + 3 * (1 - u) * u * u * b + u * u * u;
  let low = 0;
  let high = 1;
  for (let i = 0; i < 24; i++) {
    const middle = (low + high) / 2;
    if (curve(middle, 0.3, 0.15) < x) low = middle;
    else high = middle;
  }
  return curve((low + high) / 2, 0.1, 1);
}

function loadImage(src) {
  return new Promise((resolve, reject) => {
    const image = new Image();
    image.onload = () => resolve(image);
    image.onerror = reject;
    image.src = src;
  });
}

function boxBlur(source, width, height, radius) {
  const span = 2 * radius + 1;
  const rows = new Float32Array(source.length);
  const out = new Float32Array(source.length);
  for (let y = 0; y < height; y++) {
    const o = y * width;
    let sum = 0;
    for (let x = -radius; x <= radius; x++) sum += source[o + clamp(x, 0, width - 1)];
    for (let x = 0; x < width; x++) {
      rows[o + x] = sum / span;
      sum += source[o + Math.min(width - 1, x + radius + 1)] - source[o + Math.max(0, x - radius)];
    }
  }
  for (let x = 0; x < width; x++) {
    let sum = 0;
    for (let y = -radius; y <= radius; y++) sum += rows[clamp(y, 0, height - 1) * width + x];
    for (let y = 0; y < height; y++) {
      out[y * width + x] = sum / span;
      sum += rows[Math.min(height - 1, y + radius + 1) * width + x] - rows[Math.max(0, y - radius) * width + x];
    }
  }
  return out;
}

// The wordmark as two textures: the sharp mask, and a small one holding two blurs of it
// (red: a tight one read as a height map for the bevel; green: a wide one for the glow).
function wordmarkTextures(image) {
  const width = 2048;
  const logoWidth = width / (1 + 2 * PAD);
  const pad = (width - logoWidth) / 2;
  const height = Math.round(logoWidth * LOGO_RATIO + 2 * pad);

  const sharp = document.createElement("canvas");
  sharp.width = width;
  sharp.height = height;
  sharp.getContext("2d").drawImage(image, pad, pad, logoWidth, logoWidth * LOGO_RATIO);

  const softWidth = 512;
  const softHeight = Math.round((height * softWidth) / width);
  const small = document.createElement("canvas");
  small.width = softWidth;
  small.height = softHeight;
  const context = small.getContext("2d", { willReadFrequently: true });
  context.drawImage(sharp, 0, 0, softWidth, softHeight);
  const pixels = context.getImageData(0, 0, softWidth, softHeight).data;

  const alpha = new Float32Array(softWidth * softHeight);
  for (let i = 0; i < alpha.length; i++) alpha[i] = pixels[i * 4 + 3] / 255;
  const thrice = (radius) => {
    let result = alpha;
    for (let pass = 0; pass < 3; pass++) result = boxBlur(result, softWidth, softHeight, radius);
    return result;
  };
  const tight = thrice(2);
  const wide = thrice(14);

  // Data textures start at the bottom row; the canvas starts at the top.
  const data = new Uint8Array(softWidth * softHeight * 4);
  for (let y = 0; y < softHeight; y++) {
    for (let x = 0; x < softWidth; x++) {
      const from = y * softWidth + x;
      const to = ((softHeight - 1 - y) * softWidth + x) * 4;
      data[to] = Math.round(tight[from] * 255);
      data[to + 1] = Math.round(wide[from] * 255);
      data[to + 3] = 255;
    }
  }
  const soft = new DataTexture(data, softWidth, softHeight);
  soft.minFilter = LinearFilter;
  soft.magFilter = LinearFilter;
  soft.needsUpdate = true;

  const mask = new CanvasTexture(sharp);
  mask.anisotropy = 4;
  return { mask, soft, softTexel: new Vector2(1 / softWidth, 1 / softHeight) };
}

// The burst of rays behind the wordmark. It is an ordinary element under the text, so it
// never sits over the copy the way the canvas would.
function buildRays(rays) {
  // Radii of the oval the rays start from, in the SVG's 1000-unit box. The aura is 2.5
  // wordmarks wide, so the wordmark itself reaches 200 units either side of the centre.
  const a = 245;
  const b = 112;
  const lengths = [150, 62, 104, 46];
  const count = 144;
  let lines = "";
  for (let i = 0; i < count; i++) {
    const angle = (i / count) * Math.PI * 2;
    const cos = Math.cos(angle);
    const sin = Math.sin(angle);
    const start = ((a * b) / Math.hypot(b * cos, a * sin)) * 1.1;
    const end = start + lengths[i % 4] * (0.85 + 0.5 * Math.abs(Math.sin(i * 12.9898)));
    // The burst opens from the top and runs round both sides.
    const turn = Math.abs(Math.atan2(cos, -sin)) / Math.PI;
    lines += `<line pathLength="1" x1="${(start * cos).toFixed(1)}" y1="${(start * sin).toFixed(1)}" x2="${(
      end * cos
    ).toFixed(1)}" y2="${(end * sin).toFixed(1)}" style="--d:${(0.35 + turn * 0.9).toFixed(2)}s"/>`;
  }
  rays.innerHTML = lines;
  rays.style.cssText = "stroke-width:0.6";
}

export async function createHero({ onGold }) {
  const body = document.body;
  const hero = document.getElementById("hero");
  const canvas = document.getElementById("stage");
  const wordmark = document.getElementById("wordmark");
  const touchButton = document.getElementById("touch");
  const still = matchMedia("(prefers-reduced-motion: reduce)");

  buildRays(document.getElementById("rays"));

  let gold = false;
  const turnGold = () => {
    if (gold) return;
    gold = true;
    body.classList.remove("is-dormant");
    body.classList.add("is-gold");
    onGold?.();
  };

  // Without WebGL the page still works: a click gilds the <img> wordmark with CSS.
  let renderer;
  try {
    renderer = new WebGLRenderer({ canvas, alpha: true, antialias: true, powerPreference: "high-performance" });
  } catch {
    body.classList.add("no-gl");
    hero.addEventListener("click", (event) => {
      if (!event.target.closest("a")) turnGold();
    });
    return { wake: turnGold };
  }
  renderer.setClearColor(0x000000, 0);

  const [wordmarkImage, handTexture] = await Promise.all([
    loadImage("assets/wordmark.svg"),
    new TextureLoader().loadAsync(HAND.src),
  ]);
  handTexture.premultiplyAlpha = true;
  handTexture.anisotropy = 4;
  handTexture.needsUpdate = true;

  const scene = new Scene();
  const camera = new PerspectiveCamera(FOV, 1, 10, 10000);
  const flat = { transparent: true, premultipliedAlpha: true, depthTest: false, depthWrite: false };
  const unitPlane = new PlaneGeometry(1, 1);

  // Stage size in CSS pixels, and the length unit the dither cells scale by.
  const stage = { width: 1, height: 1, unit: 1 };
  const toScene = (x, y) => [x - stage.width / 2, stage.height / 2 - y];

  const wave = new Mesh(
    unitPlane,
    new ShaderMaterial({
      ...flat,
      vertexShader: VERTEX,
      fragmentShader: WAVE_FRAGMENT,
      uniforms: {
        uHero: { value: new Vector2(1, 1) },
        uOrigin: { value: new Vector2() },
        uFront: { value: 0 },
        uBand: { value: 200 },
        uTime: { value: 0 },
        uUnit: { value: 1 },
        uIntensity: { value: 1 },
      },
    }),
  );
  wave.visible = false;
  wave.renderOrder = 0;

  const textures = wordmarkTextures(wordmarkImage);
  const logo = new Mesh(
    unitPlane,
    new ShaderMaterial({
      ...flat,
      vertexShader: VERTEX,
      fragmentShader: LOGO_FRAGMENT,
      uniforms: {
        uMask: { value: textures.mask },
        uSoft: { value: textures.soft },
        uSoftTexel: { value: textures.softTexel },
        uPlaneSize: { value: new Vector2(1, 1) },
        uPlaneOrigin: { value: new Vector2() },
        uHero: { value: new Vector2(1, 1) },
        uPointer: { value: new Vector2() },
        uPointerOn: { value: 1 },
        uOrigin: { value: new Vector2() },
        uFront: { value: -1e4 },
        uBand: { value: 200 },
        uGild: { value: 0 },
        uGlow: { value: 0 },
        uTime: { value: 0 },
        uUnit: { value: 1 },
      },
    }),
  );
  logo.renderOrder = 1;

  // The hand turns about its gold fingertip, so that is where its geometry's origin goes.
  const handGeometry = new PlaneGeometry(1, 1);
  handGeometry.translate(0.5 - HAND.tipX / HAND.width, HAND.tipY / HAND.height - 0.5, 0);
  const hand = new Mesh(
    handGeometry,
    new ShaderMaterial({
      ...flat,
      vertexShader: VERTEX,
      fragmentShader: HAND_FRAGMENT,
      uniforms: { uMap: { value: handTexture }, uOpacity: { value: 0 } },
    }),
  );
  hand.renderOrder = 3;

  // Beads of gold: one that swells and falls from the fingertip now and then, and a spray
  // of them on a touch.
  const dropGeometry = new SphereGeometry(1, 20, 14);
  const dropMaterial = new ShaderMaterial({
    vertexShader: DROP_VERTEX,
    fragmentShader: DROP_FRAGMENT,
    depthTest: false,
    depthWrite: false,
  });
  const drops = Array.from({ length: 16 }, () => {
    const mesh = new Mesh(dropGeometry, dropMaterial);
    mesh.visible = false;
    mesh.renderOrder = 2;
    scene.add(mesh);
    return { mesh, state: "idle", x: 0, y: 0, vx: 0, vy: 0, radius: 1, age: 0, life: 1 };
  });
  const freeDrop = () => drops.find((drop) => drop.state === "idle");

  scene.add(wave, logo, hand);

  // --- Pointer -------------------------------------------------------------------------

  // Where the pointer is on the page, whether it is a mouse, and whether it is over
  // something that should keep its own cursor.
  const pointer = { clientX: 0, clientY: 0, seen: false, mouse: false, busy: false };
  // A tap sends the hand to that point for a moment; then it goes back to rest.
  const tap = { x: 0, y: 0, until: 0 };
  const busyTarget = (target) => Boolean(target.closest?.("a, button:not(.touch)"));

  addEventListener("pointermove", (event) => {
    pointer.clientX = event.clientX;
    pointer.clientY = event.clientY;
    pointer.seen = true;
    pointer.mouse = event.pointerType === "mouse";
    pointer.busy = busyTarget(event.target);
  });
  document.documentElement.addEventListener("pointerleave", () => {
    pointer.seen = false;
  });

  // --- The touch -----------------------------------------------------------------------

  const state = {
    // The hand's fingertip, in hero pixels, and its velocity.
    x: 0,
    y: 0,
    vx: 0,
    vy: 0,
    placed: false,
    opacity: 0,
    lean: 0,
    pressedAt: -10,
    waveAt: -10,
    waveRadius: 1,
    glow: 0,
    nextDrip: 2.2,
    active: false,
  };
  let now = 0;

  function touch(x, y) {
    state.pressedAt = now;
    if (still.matches) {
      logo.material.uniforms.uGild.value = 1;
      turnGold();
      return;
    }
    const band = 200 * stage.unit;
    wave.material.uniforms.uOrigin.value.set(x, y);
    logo.material.uniforms.uOrigin.value.set(x, y);
    wave.material.uniforms.uIntensity.value = gold ? 0.55 : 0.95;
    state.waveRadius = Math.hypot(Math.max(x, stage.width - x), Math.max(y, stage.height - y)) + band;
    state.waveAt = now;
    wave.visible = true;

    for (let i = 0; i < 7; i++) {
      const drop = freeDrop();
      if (!drop) break;
      const angle = Math.PI * (0.08 + 0.84 * Math.random());
      const speed = (150 + 380 * Math.random()) * stage.unit;
      Object.assign(drop, {
        state: "fly",
        x,
        y,
        vx: Math.cos(angle) * speed,
        vy: -Math.sin(angle) * speed * 0.9,
        radius: hand.scale.y * (0.004 + 0.006 * Math.random()),
        age: 0,
        life: 0.8 + 0.6 * Math.random(),
      });
    }
    turnGold();
  }

  // A mouse touches on the press. A finger touches on the tap, so that a scroll that starts
  // on the stage is not taken for one.
  const place = (event) => {
    const rect = hero.getBoundingClientRect();
    return [event.clientX - rect.left, event.clientY - rect.top];
  };
  let pressedWith = "mouse";
  hero.addEventListener("pointerdown", (event) => {
    pressedWith = event.pointerType;
    if (event.pointerType !== "mouse" || event.button !== 0 || busyTarget(event.target)) return;
    touch(...place(event));
  });
  hero.addEventListener("click", (event) => {
    if (pressedWith === "mouse" || event.detail === 0 || busyTarget(event.target)) return;
    const [x, y] = place(event);
    // Let the hand reach the spot first.
    Object.assign(tap, { x, y, until: now + 1.3 });
    setTimeout(() => touch(x, y), 260);
  });
  // The hint is a real button, so the keyboard can give the touch too.
  touchButton.addEventListener("click", (event) => {
    if (event.detail === 0) touch(state.x, state.y);
  });

  // --- Frame ---------------------------------------------------------------------------

  function resize(width, height) {
    stage.width = width;
    stage.height = height;
    stage.unit = clamp(Math.min(width, height) / 520, 1, 1.6);
    renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
    renderer.setSize(width, height, false);
    camera.aspect = width / height;
    camera.position.z = height / 2 / Math.tan((FOV * Math.PI) / 360);
    camera.far = camera.position.z * 3;
    camera.updateProjectionMatrix();
    wave.scale.set(width, height, 1);
    for (const material of [wave.material, logo.material]) {
      material.uniforms.uHero.value.set(width, height);
      material.uniforms.uUnit.value = stage.unit;
      material.uniforms.uBand.value = 200 * stage.unit;
    }
  }

  function frame(milliseconds) {
    const previous = now;
    now = milliseconds / 1000;
    const dt = clamp(now - previous, 0.001, 0.05);

    const heroRect = hero.getBoundingClientRect();
    const markRect = wordmark.getBoundingClientRect();
    if (Math.abs(heroRect.width - stage.width) > 0.5 || Math.abs(heroRect.height - stage.height) > 0.5) {
      resize(heroRect.width, heroRect.height);
    }

    // The wordmark, over its place in the layout.
    const mark = { x: markRect.left - heroRect.left, y: markRect.top - heroRect.top, w: markRect.width, h: markRect.height };
    const pad = mark.w * PAD;
    const logoUniforms = logo.material.uniforms;
    logoUniforms.uPlaneOrigin.value.set(mark.x - pad, mark.y - pad);
    logoUniforms.uPlaneSize.value.set(mark.w + 2 * pad, mark.h + 2 * pad);
    logo.scale.set(mark.w + 2 * pad, mark.h + 2 * pad, 1);
    logo.position.set(...toScene(mark.x + mark.w / 2, mark.y + mark.h / 2), 0);

    // Where the fingertip should be: under the mouse while it is on the stage, otherwise
    // resting over the wordmark as on the brand board.
    const px = pointer.clientX - heroRect.left;
    const py = pointer.clientY - heroRect.top;
    const onStage = pointer.seen && px >= 0 && py >= 0 && px <= stage.width && py <= stage.height;
    const active = onStage && pointer.mouse && !pointer.busy;
    if (active !== state.active) {
      state.active = active;
      body.classList.toggle("hand-on", active);
    }
    let targetX = mark.x + mark.w * 0.3;
    let targetY = mark.y - mark.h * 0.1 + (still.matches ? 0 : Math.sin(now * 1.1) * 5);
    let follow = 3.5;
    if (active) {
      targetX = px;
      targetY = py;
      follow = 18;
    } else if (now < tap.until) {
      targetX = tap.x;
      targetY = tap.y;
      follow = 12;
    }
    if (!state.placed) {
      state.placed = true;
      state.x = targetX + mark.w * 0.12;
      state.y = targetY - mark.w * 0.2;
    }
    const k = 1 - Math.exp(-dt * follow);
    const nextX = state.x + (targetX - state.x) * k;
    const nextY = state.y + (targetY - state.y) * k;
    state.vx += ((nextX - state.x) / dt - state.vx) * 0.25;
    state.vy += ((nextY - state.y) / dt - state.vy) * 0.25;
    state.x = nextX;
    state.y = nextY;

    // The press: a short dip of the finger.
    const sincePress = now - state.pressedAt;
    const press = sincePress < 0.45 ? Math.sin((sincePress / 0.45) * Math.PI) ** 2 : 0;

    const handHeight = clamp(mark.w * 0.7, 250, 620);
    hand.scale.set((handHeight * HAND.width) / HAND.height, handHeight, 1);
    hand.position.set(...toScene(state.x, state.y + press * 7 * stage.unit), 0);
    // The arm trails the fingertip a little, and tips into the direction of travel.
    state.lean += (clamp(state.vx * 0.00016, -0.22, 0.22) - state.lean) * (1 - Math.exp(-dt * 9));
    hand.rotation.z = state.lean + press * 0.035;
    hand.rotation.y = clamp(-state.vx * 0.00022, -0.35, 0.35);
    hand.rotation.x = clamp(state.vy * 0.00022, -0.3, 0.3) - press * 0.12;
    state.opacity += (1 - state.opacity) * (1 - Math.exp(-dt * 3));
    hand.material.uniforms.uOpacity.value = state.opacity;

    logoUniforms.uPointer.value.set(state.x, state.y);
    logoUniforms.uTime.value = now;

    // The wave.
    const sinceWave = now - state.waveAt;
    if (sinceWave < WAVE_SECONDS) {
      const front = ease(sinceWave / WAVE_SECONDS) * state.waveRadius;
      wave.material.uniforms.uFront.value = front;
      wave.material.uniforms.uTime.value = sinceWave;
      logoUniforms.uFront.value = front;
    } else if (wave.visible) {
      wave.visible = false;
      logoUniforms.uGild.value = 1;
    }
    if (gold) state.glow = Math.min(1, state.glow + dt / 1.8);
    logoUniforms.uGlow.value = state.glow * (0.85 + 0.15 * Math.sin(now * 0.9));

    // The drip from the fingertip.
    if (!still.matches && now > state.nextDrip) {
      state.nextDrip = now + 2.4 + Math.random() * 2;
      const drop = freeDrop();
      if (drop) Object.assign(drop, { state: "swell", age: 0, life: 3, radius: handHeight * 0.0105 });
    }
    for (const drop of drops) {
      if (drop.state === "idle") continue;
      drop.age += dt;
      let size = drop.radius;
      let stretch = 1;
      if (drop.state === "swell") {
        const grown = clamp(drop.age / 0.8, 0, 1);
        size *= grown;
        stretch = 1.35;
        drop.x = state.x;
        drop.y = state.y + size * 0.9 + press * 7 * stage.unit;
        if (grown === 1) Object.assign(drop, { state: "fall", vx: state.vx * 0.25, vy: Math.max(0, state.vy * 0.25) });
      } else {
        drop.vy += 1500 * stage.unit * dt;
        drop.x += drop.vx * dt;
        drop.y += drop.vy * dt;
        stretch = 1 + Math.min(0.9, Math.hypot(drop.vx, drop.vy) / 1100);
        if (drop.state === "fly") size *= clamp((drop.life - drop.age) / 0.25, 0, 1);
        if (drop.age > drop.life || drop.y > stage.height + 20) drop.state = "idle";
      }
      drop.mesh.visible = drop.state !== "idle" && size > 0.05;
      drop.mesh.position.set(...toScene(drop.x, drop.y), 0);
      drop.mesh.scale.set(size, size * stretch, size);
      drop.mesh.rotation.z = drop.state === "swell" ? 0 : Math.atan2(-drop.vx, drop.vy);
    }

    renderer.render(scene, camera);
    if (running) requestAnimationFrame(frame);
  }

  // Draw only while the stage is on screen.
  let running = false;
  new IntersectionObserver(([entry]) => {
    const visible = entry.isIntersecting;
    if (visible && !running) requestAnimationFrame(frame);
    running = visible;
  }).observe(hero);

  body.classList.add("has-gl");

  return {
    // Gild at once, with no wave: for links that jump past the stage.
    wake() {
      logo.material.uniforms.uGild.value = 1;
      turnGold();
    },
  };
}
