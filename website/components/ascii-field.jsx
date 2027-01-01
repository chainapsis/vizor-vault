"use client";
// The character picture behind the hero: the app's AsciiField
// (app/lib/core/design/widgets/ascii_field.dart), with the app's constants.
import { useEffect, useRef } from "react";

const GLYPHS = ".,:;i1tfL*oO@"; // lightest first
const COUNT = GLYPHS.length;
const CELL = 14; // two characters wide, one line tall, in CSS pixels
const OPACITY = 0.16;
const THRESHOLD = 0.47;
const RANGE = 0.44;
const FADE = 0.28;
const SCATTER_FADE = 0.05;

const mix = (a, b, t) => a + (b - a) * t;
function smoothstep(from, to, value) {
  const t = Math.min(Math.max((value - from) / (to - from), 0), 1);
  return t * t * (3 - 2 * t);
}

/** A fixed number from 0 to 1 for a cell. */
function hash(x, y) {
  let h = (Math.imul(x, 374761393) + Math.imul(y, 668265263)) & 0x7fffffff;
  h = Math.imul(h ^ (h >> 13), 1274126177) & 0x7fffffff;
  h ^= h >> 16;
  return (h & 0xffffff) / 0x1000000;
}

// Simplex noise, about -1 to 1, after Stefan Gustavson's public-domain code.
const SKEW = (Math.sqrt(3) - 1) / 2;
const UNSKEW = (3 - Math.sqrt(3)) / 6;
const DIRECTIONS = [1, 1, -1, 1, 1, -1, -1, -1, 1, 0, -1, 0, 0, 1, 0, -1];
const ORDER = (() => {
  const order = Array.from({ length: 256 }, (_, i) => i);
  let seed = 49737393;
  for (let i = 255; i > 0; i--) {
    seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff;
    const j = seed % (i + 1);
    [order[i], order[j]] = [order[j], order[i]];
  }
  return Uint8Array.from([...order, ...order]);
})();

function corner(direction, x, y) {
  const reach = 0.5 - x * x - y * y;
  if (reach < 0) return 0;
  const d = (direction & 7) * 2;
  return reach ** 4 * (DIRECTIONS[d] * x + DIRECTIONS[d + 1] * y);
}

function simplex(x, y) {
  const skewed = (x + y) * SKEW;
  const i = Math.floor(x + skewed),
    j = Math.floor(y + skewed);
  const back = (i + j) * UNSKEW;
  const x0 = x - (i - back),
    y0 = y - (j - back);
  const i1 = x0 > y0 ? 1 : 0,
    j1 = 1 - i1;
  const a = i & 255,
    b = j & 255;
  return (
    70 *
    (corner(ORDER[a + ORDER[b]], x0, y0) +
      corner(
        ORDER[a + i1 + ORDER[b + j1]],
        x0 - i1 + UNSKEW,
        y0 - j1 + UNSKEW,
      ) +
      corner(
        ORDER[a + 1 + ORDER[b + 1]],
        x0 - 1 + 2 * UNSKEW,
        y0 - 1 + 2 * UNSKEW,
      ))
  );
}

/** How much is there at a cell: wide, slow shapes with finer ones on them. */
function level(column, row, time, atLeast) {
  const x = column * 0.032,
    y = row * 0.058;
  const wide = 0.6 * simplex(x + 0.012 * time, y - 0.03 * time);
  if (0.5 + 0.5 * (wide + 0.44) <= atLeast) return 0;
  const fine =
    0.28 * simplex(x * 2.1 - 0.033 * time + 17, y * 2.1 + 0.018 * time + 17) +
    0.12 * simplex(x * 4.7 + 0.027 * time - 9, y * 4.7 + 0.05 * time - 9);
  return 0.5 + 0.5 * (wide + fine);
}

/** How much of a cell shows: out before its character changes, in after. */
function presence(at, column, row) {
  if (at <= 0) return 0;
  let shown = 1;
  if (at < COUNT) {
    const through = at % 1;
    shown = smoothstep(0, FADE, through);
    if (at < COUNT - 1) shown *= 1 - smoothstep(1 - FADE, 1, through);
  }
  const scatter = mix(0.38, 1, smoothstep(0, 0.22, at / COUNT));
  if (scatter === 1) return shown;
  const own = hash(column, row);
  return shown * smoothstep(own - SCATTER_FADE, own + SCATTER_FADE, scatter);
}

/** The characters side by side, each in a tile half as wide as it is tall. */
function drawTiles(height) {
  const tiles = document.createElement("canvas");
  const width = Math.ceil(height / 2);
  tiles.width = width * COUNT;
  tiles.height = height;
  const context = tiles.getContext("2d");
  context.font = `500 ${height * 0.82}px ui-monospace, "SF Mono", Menlo, Consolas, monospace`;
  context.textAlign = "center";
  context.textBaseline = "middle";
  context.fillStyle = "#f7f7f7";
  for (let i = 0; i < COUNT; i++)
    context.fillText(GLYPHS[i], i * width + width / 2, height / 2);
  return tiles;
}

function start(canvas) {
  const context = canvas.getContext("2d");
  const still = matchMedia("(prefers-reduced-motion: reduce)");
  let tiles,
    cell,
    began,
    frame,
    visible = true;

  function draw(time) {
    const { width, height } = canvas;
    const columns = Math.ceil(width / cell),
      rows = Math.ceil(height / cell);
    const tile = tiles.width / COUNT;
    context.clearRect(0, 0, width, height);
    for (let row = 0; row < rows; row++) {
      const down = (row + 0.5) / rows;
      const floor = mix(THRESHOLD, 1, smoothstep(0.28, 1, down));
      const strength = OPACITY * (1 - smoothstep(0.6, 1, down));
      if (strength < 0.002) continue;
      for (let column = 0; column < columns; column++) {
        const value = level(column, row, time, floor);
        if (value <= floor) continue;
        const at = Math.min((value - floor) / RANGE, 1) ** 1.25 * COUNT;
        const alpha = strength * presence(at, column, row);
        if (alpha < 0.004) continue;
        const from = Math.min(Math.floor(at), COUNT - 1) * tile;
        context.globalAlpha = alpha;
        for (const x of [column * cell, (column + 0.5) * cell])
          context.drawImage(
            tiles,
            from,
            0,
            tile,
            tiles.height,
            x,
            row * cell,
            cell / 2,
            cell,
          );
      }
    }
  }
  const elapsed = () => (began ? (performance.now() - began) / 1000 : 0);

  // Moves only while it is on screen, and stands still under Reduce Motion.
  function schedule() {
    cancelAnimationFrame(frame);
    if (!visible || still.matches) return;
    frame = requestAnimationFrame((now) => {
      began ??= now;
      draw(elapsed());
      schedule();
    });
  }
  const resized = new ResizeObserver(() => {
    const ratio = Math.min(devicePixelRatio || 1, 2);
    canvas.width = Math.round(canvas.clientWidth * ratio);
    canvas.height = Math.round(canvas.clientHeight * ratio);
    if (!canvas.width || !canvas.height) return;
    cell = CELL * ratio;
    tiles = drawTiles(Math.round(cell));
    draw(elapsed());
    canvas.classList.add("ready");
  });
  const seen = new IntersectionObserver((entries) => {
    visible = entries.at(-1).isIntersecting;
    schedule();
  });
  resized.observe(canvas);
  seen.observe(canvas);
  still.addEventListener("change", schedule);
  return () => {
    cancelAnimationFrame(frame);
    resized.disconnect();
    seen.disconnect();
    still.removeEventListener("change", schedule);
  };
}

export default function AsciiField() {
  const canvas = useRef(null);
  useEffect(() => start(canvas.current), []);
  return <canvas ref={canvas} className="ascii-field" aria-hidden="true" />;
}
