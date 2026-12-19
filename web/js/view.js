// The Mac's screen: decodes video (H.264 through WebCodecs, or JPEG), fits it to the stage,
// handles local zoom and pan, and draws the Mac's pointer on top.
import { app, prefs, send, $, emit } from './core.js';

const stage = $('#stage');
const surface = $('#surface');
const canvas = $('#screen');
const cursorEl = $('#cursor');
const ctx = canvas.getContext('2d', { alpha: false, desynchronized: true });

let decoder = null;
let codec = '';
let waitingKey = true;
let videoW = 0, videoH = 0;
let lastDesc = '';
let frames = 0;

// Fitted size of the screen inside the stage (CSS px), and the user's zoom on top.
const fit = { x: 0, y: 0, w: 0, h: 0 };
const zoom = { s: 1, tx: 0, ty: 0 };

// H.264 through WebCodecs when the browser can; otherwise the Mac sends JPEG pictures instead. A browser that
// claims WebCodecs but can't decode the stream is found out on the first frames and switched for this visit.
let h264 = typeof window.VideoDecoder === 'function' && sessionStorage.getItem('reach.noh264') !== '1';
export const canDecodeH264 = () => h264;
let failures = 0;
function giveUpH264() {
  if (!h264) return;
  h264 = false;
  sessionStorage.setItem('reach.noh264', '1');
  closeDecoder();
  emit('nodecode');
}

// ---- Video ----

export function configure(cfg) {
  codec = cfg.codec;
  // A new size (another quality or display) takes effect with its first picture, so the old one stays up until
  // then instead of the screen going blank or jumping in between. JPEG frames resize themselves.
  if (!videoW || codec === 'jpeg') sizeTo(cfg.w, cfg.h);
  if (codec === 'jpeg') { closeDecoder(); waitingKey = false; return; }
  if (decoder && decoder.state === 'configured' && cfg.desc === lastDesc) return;
  lastDesc = cfg.desc;
  closeDecoder();
  const description = Uint8Array.from(atob(cfg.desc), (c) => c.charCodeAt(0));
  decoder = new VideoDecoder({
    output: (frame) => {
      failures = 0;
      if (frame.displayWidth !== videoW || frame.displayHeight !== videoH) sizeTo(frame.displayWidth, frame.displayHeight);
      ctx.drawImage(frame, 0, 0, videoW, videoH);
      frame.close();
      frames++;
    },
    error: (e) => {
      console.warn('decoder error', e);
      if (++failures >= 3) { giveUpH264(); return; }
      closeDecoder();
      lastDesc = '';
      waitingKey = true;
      send({ t: 'kf' });
    },
  });
  const config = { codec, codedWidth: cfg.w, codedHeight: cfg.h, description, optimizeForLatency: true };
  VideoDecoder.isConfigSupported(config).then((r) => { if (!r.supported) giveUpH264(); }, () => {});
  try {
    decoder.configure({ codec, codedWidth: cfg.w, codedHeight: cfg.h, description, optimizeForLatency: true, hardwareAcceleration: 'prefer-hardware' });
  } catch (e) {
    // Some browsers reject the hardware hint; try without it.
    try { decoder.configure({ codec, codedWidth: cfg.w, codedHeight: cfg.h, description, optimizeForLatency: true }); }
    catch (e2) { console.warn(e2); giveUpH264(); }
  }
  waitingKey = true;
}

function closeDecoder() {
  if (decoder) { try { decoder.close(); } catch {} }
  decoder = null;
}

let jpegBusy = false;
export function frame(type, key, ts, data) {
  if (type === 2) {
    if (jpegBusy) return; // drop if the last one is still decoding
    jpegBusy = true;
    createImageBitmap(new Blob([data], { type: 'image/jpeg' })).then((bmp) => {
      if (bmp.width !== videoW || bmp.height !== videoH) { videoW = bmp.width; videoH = bmp.height; canvas.width = videoW; canvas.height = videoH; layout(); }
      ctx.drawImage(bmp, 0, 0); bmp.close(); frames++;
    }).catch(() => {}).finally(() => { jpegBusy = false; });
    return;
  }
  if (!decoder || decoder.state !== 'configured') return;
  if (waitingKey && !key) return;
  if (key) waitingKey = false;
  // If decoding falls behind, skip ahead to the next keyframe.
  if (decoder.decodeQueueSize > 6 && !key) { waitingKey = true; send({ t: 'kf' }); return; }
  try {
    decoder.decode(new EncodedVideoChunk({ type: key ? 'key' : 'delta', timestamp: ts * 1000, data }));
  } catch (e) { waitingKey = true; send({ t: 'kf' }); }
}

function sizeTo(w, h) {
  if (w === videoW && h === videoH) return;
  videoW = w; videoH = h;
  canvas.width = w; canvas.height = h;
  layout();
}

/// Blank (black) until the next picture arrives.
export function clearPicture() { ctx.clearRect(0, 0, canvas.width, canvas.height); }

export function resetVideo() {
  closeDecoder();
  lastDesc = '';
  waitingKey = true;
}

export function fps() { const f = frames; frames = 0; return f; }

// ---- Layout and zoom ----

export function layout() {
  const sw = stage.clientWidth, sh = stage.clientHeight;
  const d = currentDisplay();
  const aw = videoW || (d ? d.w : 16), ah = videoH || (d ? d.h : 10);
  const scale = Math.min(sw / aw, sh / ah);
  fit.w = Math.round(aw * scale); fit.h = Math.round(ah * scale);
  fit.x = Math.round((sw - fit.w) / 2); fit.y = Math.round((sh - fit.h) / 2);
  // Stretched (TV mode): the Mac's screen fills the whole stage, a little wider or taller than it really is.
  if (stretchOn) { fit.w = sw; fit.h = sh; fit.x = 0; fit.y = 0; }
  surface.style.width = fit.w + 'px';
  surface.style.height = fit.h + 'px';
  // Filling only makes sense in landscape; upright, the screen is fitted again until the phone turns back.
  if (fillOn) { if (sw > sh) cover(); else { zoom.s = 1; zoom.tx = zoom.ty = 0; apply(); } return; }
  clampZoom();
  apply();
}

let fillOn = false;
function cover() {
  const sw = stage.clientWidth, sh = stage.clientHeight;
  const s = Math.max(sw / fit.w, sh / fit.h);
  zoom.s = s; zoom.tx = (sw - fit.w * s) / 2 - fit.x; zoom.ty = (sh - fit.h * s) / 2 - fit.y;
  clampZoom();
  apply();
}
/// Fills the phone screen with the Mac's (no black bars; the edges are cropped), or fits it again.
export function setFill(on) { if (on) { fillOn = true; cover(); } else resetZoom(); }

let stretchOn = false;
/// TV mode's picture: 'fit' (black bars), 'zoom' (fills, cropping the edges) or 'stretch' (fills, out of shape a little).
export function setPicture(mode) {
  stretchOn = mode === 'stretch';
  fillOn = false; zoom.s = 1; zoom.tx = 0; zoom.ty = 0;
  layout();
  if (mode === 'zoom') setFill(true);
}
export const filling = () => fillOn;

function apply() {
  surface.style.transform = `translate(${fit.x + zoom.tx}px, ${fit.y + zoom.ty}px) scale(${zoom.s})`;
  placeCursor();
  emit('zoom', zoom.s);
}

function clampZoom() {
  zoom.s = Math.min(Math.max(zoom.s, 1), 8);
  const sw = stage.clientWidth, sh = stage.clientHeight;
  const w = fit.w * zoom.s, h = fit.h * zoom.s;
  // Keep the zoomed screen covering the stage where it can.
  const lo = w > sw ? sw - w - fit.x : (sw - w) / 2 - fit.x, hi = w > sw ? -fit.x : (sw - w) / 2 - fit.x;
  zoom.tx = Math.min(Math.max(zoom.tx, lo), hi);
  const loY = h > sh ? sh - h - fit.y : (sh - h) / 2 - fit.y, hiY = h > sh ? -fit.y : (sh - h) / 2 - fit.y;
  zoom.ty = Math.min(Math.max(zoom.ty, loY), hiY);
}

export function zoomAt(factor, cx, cy) {
  const r = stage.getBoundingClientRect();
  const px = cx - r.left, py = cy - r.top;
  const old = zoom.s;
  const s = Math.min(Math.max(old * factor, 1), 8);
  // Keep the point under the fingers still.
  const ox = fit.x + zoom.tx, oy = fit.y + zoom.ty;
  const ux = (px - ox) / old, uy = (py - oy) / old;
  zoom.s = s;
  zoom.tx = px - ux * s - fit.x;
  zoom.ty = py - uy * s - fit.y;
  clampZoom();
  apply();
}

export function panBy(dx, dy) {
  zoom.tx += dx; zoom.ty += dy;
  clampZoom();
  apply();
}

export function resetZoom() { fillOn = false; zoom.s = 1; zoom.tx = 0; zoom.ty = 0; apply(); }
export const zoomed = () => zoom.s > 1.01;

/// Screen position (client px) → normalized position on the Mac display (0…1).
export function toNorm(clientX, clientY) {
  const r = surface.getBoundingClientRect();
  return { x: (clientX - r.left) / r.width, y: (clientY - r.top) / r.height, inside: clientX >= r.left && clientX <= r.right && clientY >= r.top && clientY <= r.bottom };
}

/// Mac points per CSS pixel on screen (for scrolling that tracks the finger).
export function pointsPerPx() {
  const d = currentDisplay();
  const r = surface.getBoundingClientRect();
  return d && r.width ? d.w / r.width : 1;
}

export function currentDisplay() {
  return app.displays.find((d) => d.id === app.displayId) || app.displays[0];
}

// ---- Pointer ----

const cur = { x: 0.5, y: 0.5, visible: false, img: null, hx: 0, hy: 0, w: 16, h: 24 };
let pending = []; // moves the Mac hasn't confirmed yet: {s, dx, dy} in normalized units
let seq = 0;

export function nextSeq() { return ++seq; }

/// Called when the phone moves the pointer, so it moves at once instead of waiting a round trip.
export function predictMove(s, dxPts, dyPts) {
  const d = currentDisplay();
  if (!d) return;
  pending.push({ s, dx: dxPts / d.w, dy: dyPts / d.h });
  if (pending.length > 120) pending.shift();
  cur.px = clamp01((cur.px ?? cur.x) + dxPts / d.w);
  cur.py = clamp01((cur.py ?? cur.y) + dyPts / d.h);
  cur.visible = true;
  placeCursor();
  followPointer();
}

export function predictAbs(x, y) {
  cur.px = clamp01(x); cur.py = clamp01(y);
  pending = [];
  cur.visible = true;
  placeCursor();
}

export function serverCursor(x, y, s, v) {
  cur.x = x; cur.y = y; cur.visible = !!v;
  pending = pending.filter((m) => m.s > s);
  let px = x, py = y;
  for (const m of pending) { px += m.dx; py += m.dy; }
  cur.px = clamp01(px); cur.py = clamp01(py);
  placeCursor();
}

export function cursorImage(msg) {
  cur.w = msg.w; cur.h = msg.h; cur.hx = msg.hx; cur.hy = msg.hy;
  cursorEl.src = 'data:image/png;base64,' + msg.png;
  placeCursor();
}

export function cursorPos() { return { x: cur.px ?? cur.x, y: cur.py ?? cur.y }; }

function placeCursor() {
  const d = currentDisplay();
  if (!d || !cur.visible || !cursorEl.src) { cursorEl.style.display = 'none'; return; }
  const k = fit.w / d.w;                 // CSS px per Mac point (before zoom)
  const scale = Math.max(k, 14 / cur.w / Math.max(zoom.s, 1)); // never smaller than ~14px wide on screen
  const w = cur.w * scale, h = cur.h * scale;
  const x = (cur.px ?? cur.x) * fit.w - cur.hx * scale;
  const y = (cur.py ?? cur.y) * fit.h - cur.hy * scale;
  cursorEl.style.display = 'block';
  cursorEl.style.width = w + 'px';
  cursorEl.style.height = h + 'px';
  cursorEl.style.transform = `translate(${x}px, ${y}px)`;
}

/// When zoomed in, keep the pointer on screen.
function followPointer() {
  if (!prefs.followPointer || !zoomed()) return;
  const sw = stage.clientWidth, sh = stage.clientHeight;
  const p = cursorPos();
  const x = fit.x + zoom.tx + p.x * fit.w * zoom.s;
  const y = fit.y + zoom.ty + p.y * fit.h * zoom.s;
  const m = Math.min(sw, sh) * 0.15;
  let dx = 0, dy = 0;
  if (x < m) dx = m - x; else if (x > sw - m) dx = sw - m - x;
  if (y < m) dy = m - y; else if (y > sh - m) dy = sh - m - y;
  if (dx || dy) panBy(dx, dy);
}

const clamp01 = (v) => Math.min(Math.max(v, 0), 0.9999);

new ResizeObserver(() => layout()).observe(stage);
