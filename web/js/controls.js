// Touch input: the trackpad, touching the screen directly, the Mac keyboard, the toolbar and the type box.
import { app, prefs, savePrefs, send, haptic, toast, $, el, icon, emit, on } from './core.js';
import * as view from './view.js';

// ---------------------------------------------------------------------------------------------
// Keys

export const CODES = {
  return: 36, tab: 48, space: 49, delete: 51, esc: 53, caps: 57, fwddelete: 117,
  left: 123, right: 124, down: 125, up: 126, home: 115, end: 119, pgup: 116, pgdn: 121,
  f1: 122, f2: 120, f3: 99, f4: 118, f5: 96, f6: 97, f7: 98, f8: 100, f9: 101, f10: 109, f11: 103, f12: 111,
};
const SHIFTED = { '`': '~', 1: '!', 2: '@', 3: '#', 4: '$', 5: '%', 6: '^', 7: '&', 8: '*', 9: '(', 0: ')', '-': '_', '=': '+',
  '[': '{', ']': '}', '\\': '|', ';': ':', "'": '"', ',': '<', '.': '>', '/': '?' };
const MOD_SYMBOL = { cmd: '⌘', shift: '⇧', opt: '⌥', ctrl: '⌃', fn: 'fn' };
const MODS = ['ctrl', 'opt', 'shift', 'cmd', 'fn'];

// Sticky modifiers. 0 off · 1 for the next key · 2 locked on · 3 held under a finger.
const mod = { cmd: 0, shift: 0, opt: 0, ctrl: 0, fn: 0 };
const modTapAt = {};
const modUsedWhileHeld = {};
const modBefore = {};

export const activeMods = () => MODS.filter((m) => mod[m]);

function consumeMods() {
  let changed = false;
  for (const m of MODS) {
    if (mod[m] === 1) { mod[m] = 0; changed = true; }
    if (mod[m] === 3) modUsedWhileHeld[m] = true;
  }
  if (changed) refreshMods();
}

function modDown(m) {
  modBefore[m] = mod[m];
  modUsedWhileHeld[m] = false;
  if (mod[m] === 0) mod[m] = 3;
  haptic();
  refreshMods();
}

function modUp(m) {
  const before = modBefore[m];
  if (modUsedWhileHeld[m]) {
    mod[m] = before === 2 ? 2 : 0;
  } else {
    const now = Date.now();
    if (before === 0) mod[m] = 1;
    else if (before === 1) mod[m] = now - (modTapAt[m] || 0) < 400 ? 2 : 0;
    else mod[m] = 0;
    modTapAt[m] = now;
  }
  refreshMods();
}

function refreshMods() {
  document.querySelectorAll('[data-mod]').forEach((n) => {
    const s = mod[n.dataset.mod];
    n.classList.toggle('latched', s === 1 || s === 3);
    n.classList.toggle('locked', s === 2);
  });
  renderKeyLabels();
}

export function sendKey(code, extraMods = []) {
  const mods = [...new Set([...activeMods(), ...extraMods])];
  send({ t: 'key', code, mods });
  consumeMods();
}

/// A character key: plain typing goes as text (so the Mac's layout types the same character);
/// with ⌘/⌃/⌥ it goes as a shortcut on that character.
export function sendChar(c) {
  const mods = activeMods();
  const shift = mods.includes('shift');
  const others = mods.filter((m) => m !== 'shift' && m !== 'fn');
  if (others.length === 0) {
    let s = c;
    if (shift) s = SHIFTED[c] ?? c.toUpperCase();
    send({ t: 'text', s });
  } else {
    send({ t: 'char', c: c.toLowerCase(), mods: mods.filter((m) => m !== 'fn') });
  }
  consumeMods();
}

/// "cmd+shift+4", "ctrl+c", "cmd+space", "f5"…
export function sendCombo(combo) {
  const parts = combo.toLowerCase().split('+').map((s) => s.trim()).filter(Boolean);
  if (!parts.length) return;
  const keyName = parts.pop();
  const alias = { command: 'cmd', '⌘': 'cmd', option: 'opt', alt: 'opt', '⌥': 'opt', control: 'ctrl', '⌃': 'ctrl', '⇧': 'shift' };
  const mods = [...new Set([...parts.map((p) => alias[p] || p), ...activeMods()])];
  const named = { enter: 'return', backspace: 'delete', escape: 'esc', del: 'fwddelete', pageup: 'pgup', pagedown: 'pgdn' };
  const k = named[keyName] || keyName;
  if (CODES[k] != null) send({ t: 'key', code: CODES[k], mods });
  else send({ t: 'char', c: k.length === 1 ? k : k[0], mods });
  consumeMods();
}

/// Runs fn with the sticky modifiers held on the Mac (for ⌘-click and the like).
function withMods(fn) {
  const mods = activeMods();
  for (const m of mods) send({ t: 'mod', k: m, d: true });
  fn();
  for (const m of mods) send({ t: 'mod', k: m, d: false });
  if (mods.length) consumeMods();
}

function repeatable(node, fire) {
  let t1, t2;
  const stop = () => { clearTimeout(t1); clearInterval(t2); node.classList.remove('down'); };
  node.addEventListener('pointerdown', (e) => {
    e.preventDefault();
    node.setPointerCapture?.(e.pointerId);
    node.classList.add('down');
    haptic();
    fire();
    t1 = setTimeout(() => { t2 = setInterval(fire, 55); }, 420);
  });
  node.addEventListener('pointerup', stop);
  node.addEventListener('pointercancel', stop);
}

function tappable(node, fire) {
  node.addEventListener('pointerdown', (e) => { e.preventDefault(); node.classList.add('down'); haptic(); });
  const up = () => node.classList.remove('down');
  node.addEventListener('pointerup', (e) => { up(); fire(e); });
  node.addEventListener('pointercancel', up);
}

function modKey(node, m) {
  node.dataset.mod = m;
  node.addEventListener('pointerdown', (e) => { e.preventDefault(); node.setPointerCapture?.(e.pointerId); modDown(m); });
  node.addEventListener('pointerup', () => modUp(m));
  node.addEventListener('pointercancel', () => modUp(m));
}

// ---------------------------------------------------------------------------------------------
// Toolbar

export const ITEMS = {
  esc: { label: 'esc', key: 'esc' }, tab: { label: '⇥', key: 'tab', title: 'Tab' }, return: { label: '↩', key: 'return', title: 'Return' },
  delete: { label: '⌫', key: 'delete', repeat: true, title: 'Delete' }, fwddelete: { label: '⌦', key: 'fwddelete', repeat: true, title: 'Forward delete' },
  cmd: { label: '⌘', mod: 'cmd' }, opt: { label: '⌥', mod: 'opt' }, ctrl: { label: '⌃', mod: 'ctrl' }, shift: { label: '⇧', mod: 'shift' }, fn: { label: 'fn', mod: 'fn' },
  left: { icon: 'left', key: 'left', repeat: true, title: 'Left' }, right: { icon: 'right', key: 'right', repeat: true, title: 'Right' },
  up: { icon: 'up', key: 'up', repeat: true, title: 'Up' }, down: { icon: 'down', key: 'down', repeat: true, title: 'Down' },
  home: { label: 'home', key: 'home' }, end: { label: 'end', key: 'end' }, pgup: { label: 'pg↑', key: 'pgup' }, pgdn: { label: 'pg↓', key: 'pgdn' },
  copy: { label: '⌘C', combo: 'cmd+c', title: 'Copy' }, paste: { label: '⌘V', combo: 'cmd+v', title: 'Paste' }, cut: { label: '⌘X', combo: 'cmd+x', title: 'Cut' },
  undo: { label: '⌘Z', combo: 'cmd+z', title: 'Undo' }, redo: { label: '⇧⌘Z', combo: 'cmd+shift+z', title: 'Redo' },
  selectall: { label: '⌘A', combo: 'cmd+a', title: 'Select all' }, save: { label: '⌘S', combo: 'cmd+s', title: 'Save' },
  find: { label: '⌘F', combo: 'cmd+f', title: 'Find' }, newtab: { label: '⌘T', combo: 'cmd+t', title: 'New tab' },
  closetab: { label: '⌘W', combo: 'cmd+w', title: 'Close window or tab' }, quit: { label: '⌘Q', combo: 'cmd+q', title: 'Quit app' },
  switcher: { label: '⌘⇥', combo: 'cmd+tab', title: 'Switch app' }, nextwin: { label: '⌘`', combo: 'cmd+`', title: 'Next window' },
  interrupt: { label: '⌃C', combo: 'ctrl+c', title: 'Stop (terminal)' }, spotlight: { icon: 'search', sys: 'spotlight', title: 'Spotlight' },
  mission: { icon: 'mission', sys: 'mission', title: 'Mission Control' }, desktop: { icon: 'desktop', sys: 'desktop', title: 'Show desktop' },
  spaceleft: { icon: 'spaceL', sys: 'spaceleft', title: 'Desktop to the left' }, spaceright: { icon: 'spaceR', sys: 'spaceright', title: 'Desktop to the right' },
  screenshot: { icon: 'shot', shot: true, title: 'Screenshot' },
  volup: { icon: 'volUp', media: 'volup', repeat: true, title: 'Volume up' }, voldown: { icon: 'volDown', media: 'voldown', repeat: true, title: 'Volume down' },
  mute: { icon: 'mute', media: 'mute', title: 'Mute' }, play: { icon: 'play', media: 'play', title: 'Play / pause' },
  lock: { icon: 'lock', sys: 'lock', title: 'Lock the Mac' },
};

function runItem(item) {
  if (item.key) sendKey(CODES[item.key]);
  else if (item.combo) sendCombo(item.combo);
  else if (item.sys) send({ t: 'sys', a: item.sys });
  else if (item.media) send({ t: 'media', k: item.media });
  else if (item.shot) send({ t: 'shot' });
}

/// Keys in the scrolling toolbar only act once it's clear the finger isn't swiping the row:
/// a quick tap presses the key, holding still for a moment holds it (or repeats it), and any
/// sideways movement before that is left to the scroll.
function scrollSafe(node, { tap, holdStart, holdEnd }) {
  let start = null, holdTimer = 0, held = false, cancelled = false;
  const reset = () => { clearTimeout(holdTimer); node.classList.remove('down'); start = null; };
  node.addEventListener('mousedown', (e) => e.preventDefault()); // keep the phone keyboard open
  node.addEventListener('pointerdown', (e) => {
    start = { x: e.clientX, y: e.clientY, id: e.pointerId }; held = false; cancelled = false;
    // Keys with nothing to do on a hold (plain keys, the + key) never go into a hold, so a slow
    // tap still counts as a tap instead of being dropped.
    if (holdStart) holdTimer = setTimeout(() => {
      if (!start || cancelled) return;
      held = true; node.classList.add('down'); node.setPointerCapture?.(start.id); haptic(); holdStart?.();
    }, 260);
  });
  node.addEventListener('pointermove', (e) => {
    if (!start || held || cancelled) return;
    if (Math.hypot(e.clientX - start.x, e.clientY - start.y) > 8) { cancelled = true; reset(); }
  });
  node.addEventListener('pointercancel', () => { if (held) holdEnd?.(); cancelled = true; held = false; reset(); });
  node.addEventListener('pointerup', () => {
    if (!start) return;
    const wasHeld = held; reset(); held = false;
    if (cancelled) return;
    if (wasHeld) holdEnd?.();
    else { haptic(); tap(); }
  });
}

function itemButton(id, item, cls) {
  const b = el('button', { class: cls, title: item.title || item.label || id, 'aria-label': item.title || item.label || id });
  if (item.icon) b.innerHTML = icon(item.icon); else b.textContent = item.label;
  if (cls === 'tb') {
    if (item.mod) scrollSafe(b, { tap: () => { modDown(item.mod); modUp(item.mod); }, holdStart: () => modDown(item.mod), holdEnd: () => modUp(item.mod) });
    else if (item.repeat) {
      let t = 0;
      scrollSafe(b, { tap: () => runItem(item), holdStart: () => { runItem(item); t = setInterval(() => runItem(item), 55); }, holdEnd: () => clearInterval(t) });
    } else scrollSafe(b, { tap: () => runItem(item) });
    if (item.mod) b.dataset.mod = item.mod;
    return b;
  }
  if (item.mod) modKey(b, item.mod);
  else if (item.repeat) repeatable(b, () => runItem(item));
  else tappable(b, () => runItem(item));
  return b;
}

/// Shortcuts for every app, plus the ones made for the app in front on the Mac.
const shownShortcuts = () => prefs.shortcuts.filter((s) => !s.app || s.app === app.front.id);

/// The Mac's front app changed: swap in its shortcuts, leaving the key row alone if nothing changes.
export function setFront(id, name) {
  const before = shownShortcuts().map((s) => s.combo + s.label).join('|');
  app.front = { id: id || '', name: name || '' };
  if (shownShortcuts().map((s) => s.combo + s.label).join('|') !== before) renderToolbar();
}

export function renderToolbar() {
  const bar = $('#toolbar');
  bar.replaceChildren();
  for (const id of prefs.toolbar) {
    if (ITEMS[id]) bar.append(itemButton(id, ITEMS[id], 'tb'));
  }
  for (const s of shownShortcuts()) {
    const b = itemButton('custom', { label: s.label, combo: s.combo, title: s.app ? `${s.combo} (${s.appName})` : s.combo }, 'tb');
    if (s.app) b.classList.add('own');
    bar.append(b);
  }
  // The last key opens the shortcut maker.
  const add = el('button', { class: 'tb add', title: 'Add a shortcut', 'aria-label': 'Add a shortcut' }, '+');
  scrollSafe(add, { tap: () => emit('sheet', 'shortcuts') });
  bar.append(add);
  refreshMods();
}

const SYM = { ctrl: '⌃', opt: '⌥', shift: '⇧', cmd: '⌘', fn: 'fn' };
const KEY_SYM = { return: '↩', tab: '⇥', space: 'Space', delete: '⌫', fwddelete: '⌦', esc: 'esc', left: '←', right: '→', up: '↑', down: '↓',
  home: 'Home', end: 'End', pgup: 'PgUp', pgdn: 'PgDn' };
/// "cmd+shift+4" → "⇧⌘4", in the order the Mac shows modifiers.
export function prettyCombo(combo) {
  const parts = combo.toLowerCase().split('+').map((x) => x.trim()).filter(Boolean);
  const key = parts.pop() || '';
  const mods = ['ctrl', 'opt', 'shift', 'cmd', 'fn'].filter((m) => parts.includes(m)).map((m) => SYM[m]).join('');
  const k = KEY_SYM[key] || (/^f\d+$/.test(key) ? key.toUpperCase() : key.length === 1 ? key.toUpperCase() : key);
  return mods + k;
}

// ---------------------------------------------------------------------------------------------
// Keyboard

let keyboardBuilt = false;
const charKeys = [];

function buildKeyboard() {
  const kb = $('#keyboard');
  kb.replaceChildren();
  const row = (cls, ...keys) => el('div', { class: 'krow ' + (cls || '') }, ...keys);
  const char = (c) => {
    const n = el('button', { class: 'k' }, c);
    n.dataset.c = c;
    charKeys.push(n);
    repeatable(n, () => sendChar(c));
    return n;
  };
  const named = (label, code, cls = '', rep = false) => {
    const n = el('button', { class: 'k ' + cls, 'aria-label': label });
    if (label.startsWith('<svg')) n.innerHTML = label; else n.textContent = label;
    if (rep) repeatable(n, () => sendKey(code)); else tappable(n, () => sendKey(code));
    return n;
  };
  const modk = (m, label, cls = '') => { const n = el('button', { class: 'k mod ' + cls }, label); modKey(n, m); return n; };

  // Top row: media and system keys; with fn held or latched it becomes F1–F12.
  const top = row('top');
  top.id = 'fnRow';
  kb.append(top);
  renderFnRow();

  kb.append(row('', ...'`1234567890-='.split('').map(char), named('⌫', CODES.delete, 'mod w15', true)));
  kb.append(row('', named('⇥', CODES.tab, 'mod w15'), ...'qwertyuiop[]\\'.split('').map(char)));
  kb.append(row('', named('⇪', CODES.caps, 'mod w15 small'), ...'asdfghjkl;\''.split('').map(char), named('return', CODES.return, 'mod w2 small')));
  kb.append(row('', modk('shift', '⇧', 'w2'), ...'zxcvbnm,./'.split('').map(char), modk('shift', '⇧', 'w2')));
  const arrows = el('div', { class: 'arrows-v' }, named(icon('up'), CODES.up, 'mod', true), named(icon('down'), CODES.down, 'mod', true));
  const space = el('button', { class: 'k w6' }, ' ');
  repeatable(space, () => sendKey(CODES.space));
  kb.append(row('', modk('fn', 'fn', 'small'), modk('ctrl', '⌃'), modk('opt', '⌥'), modk('cmd', '⌘', 'w125'), space,
    modk('cmd', '⌘', 'w125'), named(icon('left'), CODES.left, 'mod arrow', true), arrows, named(icon('right'), CODES.right, 'mod arrow', true)));
  keyboardBuilt = true;
  renderKeyLabels();
  refreshMods();
}

function renderFnRow() {
  const top = $('#fnRow');
  if (!top) return;
  top.replaceChildren();
  const esc = el('button', { class: 'k fnk' }, 'esc');
  tappable(esc, () => sendKey(CODES.esc));
  top.append(esc);
  if (mod.fn) {
    for (let i = 1; i <= 12; i++) {
      const b = el('button', { class: 'k fnk' }, 'F' + i);
      tappable(b, () => sendKey(CODES['f' + i], ['fn']));
      top.append(b);
    }
    return;
  }
  const items = [['briDown', () => send({ t: 'media', k: 'brightdown' }), true], ['briUp', () => send({ t: 'media', k: 'brightup' }), true],
    ['mission', () => send({ t: 'sys', a: 'mission' })], ['search', () => send({ t: 'sys', a: 'spotlight' })],
    ['prev', () => send({ t: 'media', k: 'prev' })], ['play', () => send({ t: 'media', k: 'play' })], ['next', () => send({ t: 'media', k: 'next' })],
    ['mute', () => send({ t: 'media', k: 'mute' })], ['volDown', () => send({ t: 'media', k: 'voldown' }), true], ['volUp', () => send({ t: 'media', k: 'volup' }), true]];
  for (const [ic, fn, rep] of items) {
    const b = el('button', { class: 'k fnk', html: icon(ic) });
    if (rep) repeatable(b, fn); else tappable(b, fn);
    top.append(b);
  }
}

let lastFnState = 0;
function renderKeyLabels() {
  if (!keyboardBuilt) return;
  const shift = !!mod.shift;
  for (const n of charKeys) {
    const c = n.dataset.c;
    n.textContent = shift ? (SHIFTED[c] ?? c.toUpperCase()) : c;
  }
  const fnOn = mod.fn ? 1 : 0;
  if (fnOn !== lastFnState) { lastFnState = fnOn; renderFnRow(); }
}

// ---------------------------------------------------------------------------------------------
// Gestures shared by the trackpad and the screen

let momentum = null;
function stopMomentum() {
  if (momentum) { cancelAnimationFrame(momentum.raf); send({ t: 'sc', dx: 0, dy: 0, ph: 0, mph: 3 }); momentum = null; }
}

function startMomentum(vx, vy) {
  stopMomentum();
  if (Math.hypot(vx, vy) < 0.25) return; // px per ms
  let first = true;
  let last = performance.now();
  const m = { raf: 0 };
  const step = (now) => {
    const dt = Math.min(now - last, 40); last = now;
    const decay = Math.pow(0.9955, dt);
    vx *= decay; vy *= decay;
    const dx = vx * dt, dy = vy * dt;
    if (Math.hypot(vx, vy) < 0.02) { send({ t: 'sc', dx: 0, dy: 0, ph: 0, mph: 3 }); momentum = null; return; }
    send({ t: 'sc', dx, dy, ph: 0, mph: first ? 1 : 2 });
    first = false;
    m.raf = requestAnimationFrame(step);
  };
  m.raf = requestAnimationFrame(step);
  momentum = m;
}

class Velocity {
  constructor() { this.s = []; }
  add(dx, dy) { const t = performance.now(); this.s.push({ t, dx, dy }); while (this.s.length && t - this.s[0].t > 90) this.s.shift(); }
  get() {
    if (this.s.length < 2) return { x: 0, y: 0 };
    const span = Math.max(this.s[this.s.length - 1].t - this.s[0].t, 16);
    let x = 0, y = 0; for (const p of this.s) { x += p.dx; y += p.dy; }
    return { x: x / span, y: y / span };
  }
  clear() { this.s = []; }
}

const centroid = (pts) => { let x = 0, y = 0; for (const p of pts) { x += p.x; y += p.y; } return { x: x / pts.length, y: y / pts.length }; };
const spread = (pts) => (pts.length < 2 ? 0 : Math.hypot(pts[0].x - pts[1].x, pts[0].y - pts[1].y));

/// The fingers of a three- or four-finger swipe land a few hundredths of a second apart: scrolling waits this
/// long, so the first fingers don't scroll the Mac before the rest arrive.
const LANDING_MS = 90;
const radius = (pts) => { const c = centroid(pts); let r = 0; for (const p of pts) r += Math.hypot(p.x - c.x, p.y - c.y); return r / pts.length; };

/// What three fingers sideways do: as chosen here, or else as on the Mac's trackpad.
export function swipe3() {
  const g = app.gestures || {};
  return prefs.swipe3 || (g.h3 === 'pages' ? 'pages' : 'spaces');
}

/// Which Mac action a swipe or pinch with n fingers does, following the Mac's trackpad settings
/// (sent by the Mac as app.gestures; until then, macOS's own defaults).
function gestureAction(n, kind) {
  const g = { h4: 'spaces', v3: true, v4: true, mission: true, expose: false, launchpad: true, desktop: true, ...(app.gestures || {}) };
  if (kind === 'pinchin') return g.launchpad ? 'launchpad' : null;
  if (kind === 'spread') return g.desktop ? 'desktop' : null;
  if (kind === 'up' || kind === 'down') {
    if (!(n >= 4 ? g.v4 : g.v3)) return null;
    return kind === 'up' ? (g.mission ? 'mission' : null) : (g.expose ? 'appwindows' : null);
  }
  // Sideways. Swiping between pages takes three fingers, and desktops then take four, as on the Mac.
  const pages = n === 3 && swipe3() === 'pages';
  if (pages) return kind === 'right' ? 'back' : 'forward';
  return kind === 'left' ? 'spaceright' : 'spaceleft';
}

const GESTURE_NAMES = { mission: 'Mission Control', appwindows: 'App windows', spaceleft: '← Desktop', spaceright: 'Desktop →',
  back: '← Back', forward: 'Forward →', launchpad: 'Apps', desktop: 'Desktop' };

/// A small label while three or more fingers are down, so it's clear the phone saw the gesture.
let hintNode = null, hintTimer = 0;
function gestureHint(text, linger = 0) {
  if (!hintNode) { hintNode = el('div', { id: 'gestureHint' }); document.body.append(hintNode); }
  clearTimeout(hintTimer);
  if (text) { hintNode.textContent = text; hintNode.classList.add('on'); }
  if (!text || linger) hintTimer = setTimeout(() => hintNode.classList.remove('on'), text ? linger : 0);
}

/// Three or more fingers, as on a Mac trackpad: swipe up, down or sideways, or pinch four fingers together
/// or apart. One action per touch. Each finger is measured from where it landed, so a finger that slips
/// off the glass partway, or a thumb that travels further than the fingers in a pinch, doesn't spoil it.
class MultiFinger {
  constructor() { this.n = 0; this.done = false; this.starts = new Map(); }
  /// (Re)start from where the fingers are now: when the third finger lands, and again for each finger after it.
  begin(pts) {
    if (this.done) return;
    this.n = Math.max(this.n, pts.size);
    this.starts = new Map([...pts].map(([id, p]) => [id, { x: p.x, y: p.y }]));
    this.c0 = centroid([...this.starts.values()]);
    gestureHint(this.n + ' fingers');
  }
  move(pts) {
    if (this.done) return;
    let mx = 0, my = 0, rad = 0, k = 0;
    for (const [id, p] of pts) {
      const s = this.starts.get(id);
      if (!s) continue;
      const dx = p.x - s.x, dy = p.y - s.y;
      const ux = s.x - this.c0.x, uy = s.y - this.c0.y, l = Math.hypot(ux, uy) || 1;
      mx += dx; my += dy; rad += (dx * ux + dy * uy) / l; k++;
    }
    if (!k) return;
    mx /= k; my /= k; rad /= k;
    const travel = Math.hypot(mx, my);
    let kind = null;
    // Pinch: the fingers close in on (or open from) the middle more than the hand as a whole moves.
    if (this.n >= 4 && Math.abs(rad) > 22 && Math.abs(rad) > travel) kind = rad < 0 ? 'pinchin' : 'spread';
    else if (travel > 36 && travel > Math.abs(rad)) kind = Math.abs(my) > Math.abs(mx) ? (my < 0 ? 'up' : 'down') : (mx < 0 ? 'left' : 'right');
    if (!kind) return;
    this.done = true;
    const a = gestureAction(this.n, kind);
    if (a) { send({ t: 'sys', a }); haptic('medium'); }
    gestureHint(a ? GESTURE_NAMES[a] : 'Off on the Mac', 900);
  }
  end() { if (!this.done) gestureHint(null); }
}

function pointerAccel(dx, dy, dt) {
  const v = Math.hypot(dx, dy) / Math.max(dt, 4);  // px per ms
  const g = prefs.speed * (1.15 + 2.4 * Math.min(Math.max(v - 0.12, 0), 1.6));
  return [dx * g, dy * g];
}

function moveBy(dx, dy) {
  const s = view.nextSeq();
  send({ t: 'mv', dx, dy, s });
  view.predictMove(s, dx, dy);
}

function click(b, n, at) {
  withMods(() => {
    if (at) { send({ t: 'click', b, n, x: at.x, y: at.y }); view.predictAbs(at.x, at.y); }
    else send({ t: 'click', b, n });
  });
}

/// Relative pointer, like a laptop trackpad. Used by the trackpad pane, and by the screen in "pointer" mode.
class Trackpad {
  constructor(node, { pinchZoomsView = false } = {}) {
    this.node = node;
    this.pinchZoomsView = pinchZoomsView;
    this.pts = new Map();
    this.reset();
    this.lastTap = { t: 0, n: 0 };
    node.addEventListener('pointerdown', (e) => this.down(e));
    node.addEventListener('pointermove', (e) => this.move(e));
    node.addEventListener('pointerup', (e) => this.up(e));
    node.addEventListener('pointercancel', (e) => this.up(e, true));
  }

  reset() { this.mode = null; this.maxN = 0; this.moved = 0; this.moved2 = false; this.vel = new Velocity(); this.multi = new MultiFinger(); this.dragging = false; this.tapDrag = false; }

  down(e) {
    e.preventDefault();
    this.node.setPointerCapture?.(e.pointerId);
    stopMomentum();
    if (this.pts.size === 0) {
      this.reset();
      this.t0 = performance.now();
      this.tapDrag = this.t0 - this.lastTap.t < 260; // tap, then touch again and move: drag
      clearTimeout(this.hold);
      this.hold = setTimeout(() => {
        if (this.pts.size === 1 && this.moved < 6 && !this.mode) { this.startDrag(); }
      }, 480);
    }
    this.pts.set(e.pointerId, { x: e.clientX, y: e.clientY, t: performance.now() });
    this.maxN = Math.max(this.maxN, this.pts.size);
    if (this.pts.size === 2) { this.t2 = performance.now(); this.c0 = centroid([...this.pts.values()]); this.d0 = spread([...this.pts.values()]); this.dLast = this.d0; }
    if (this.pts.size >= 3 && this.mode !== 'drag') {
      if (this.mode === 'scroll') send({ t: 'sc', dx: 0, dy: 0, ph: 4, mph: 0 });
      this.mode = 'multi';
      this.multi.begin(this.pts);
    }
  }

  startDrag() {
    this.mode = 'drag';
    this.dragging = true;
    this.node.classList.add('dragging');
    haptic('medium');
    withMods(() => send({ t: 'btn', b: 0, d: true, n: 1 }));
  }

  move(e) {
    const p = this.pts.get(e.pointerId);
    if (!p) return;
    const events = e.getCoalescedEvents ? e.getCoalescedEvents() : [e];
    const last = events[events.length - 1] || e;
    const nx = last.clientX, ny = last.clientY;
    const dx = nx - p.x, dy = ny - p.y, dt = performance.now() - p.t;
    p.x = nx; p.y = ny; p.t = performance.now();
    if (!dx && !dy) return;
    const n = this.pts.size;

    if (n === 1 && this.maxN === 1) {
      this.moved += Math.hypot(dx, dy);
      if (!this.mode && this.moved > 3) {
        clearTimeout(this.hold);
        if (this.tapDrag) this.startDrag(); else this.mode = 'move';
      }
      if (this.mode === 'move' || this.mode === 'drag') { const [ax, ay] = pointerAccel(dx, dy, dt); moveBy(ax, ay); }
      return;
    }
    clearTimeout(this.hold);
    if (this.mode === 'multi') { this.multi.move(this.pts); return; }
    if (n === 2) {
      const pts = [...this.pts.values()];
      const c = centroid(pts), d = spread(pts);
      if (!this.mode || this.mode === 'move') {
        const travel = Math.hypot(c.x - this.c0.x, c.y - this.c0.y);
        if (travel > 8) this.moved2 = true; // moved: not a two-finger tap
        if (this.pinchZoomsView && this.d0 > 0 && Math.abs(d / this.d0 - 1) > 0.12) this.mode = 'pinch';
        else if (travel > 4 && performance.now() - this.t2 > LANDING_MS) { this.mode = 'scroll'; this.scrollStarted = false; this.cLast = c; }
        else if (this.d0 > 0 && Math.abs(d / this.d0 - 1) > 0.18) this.mode = 'pinch';
        if (this.mode === 'pinch') { this.dLast = d; this.cLast = c; }
      }
      if (this.mode === 'scroll') {
        // Moved finger reports half the centroid change each, so use the centroid delta.
        const cdx = c.x - this.cLast.x, cdy = c.y - this.cLast.y;
        this.cLast = c;
        const k = 1.6 * prefs.scrollSpeed * (prefs.natural ? 1 : -1);
        this.vel.add(cdx * k, cdy * k);
        send({ t: 'sc', dx: cdx * k, dy: cdy * k, ph: this.scrollStarted ? 2 : 1, mph: 0 });
        this.scrollStarted = true;
      } else if (this.mode === 'pinch') {
        const f = d / (this.dLast || d);
        this.dLast = d;
        // On the trackpad pane, zoom the view around the Mac pointer; on the screen, around the fingers.
        if (this.pinchZoomsView) view.zoomAt(f, c.x, c.y);
        else {
          const cp = view.cursorPos();
          const r = $('#surface').getBoundingClientRect();
          view.zoomAt(f, r.left + cp.x * r.width, r.top + cp.y * r.height);
        }
        if (this.pinchZoomsView && this.cLast) view.panBy(c.x - this.cLast.x, c.y - this.cLast.y);
        this.cLast = c;
      }
      return;
    }
  }

  up(e, cancelled = false) {
    if (!this.pts.has(e.pointerId)) return;
    this.pts.delete(e.pointerId);
    if (this.pts.size > 0) return;
    clearTimeout(this.hold);
    const dt = performance.now() - this.t0;
    if (this.mode === 'multi') this.multi.end();
    if (this.mode === 'drag') {
      send({ t: 'btn', b: 0, d: false, n: 1 });
      this.node.classList.remove('dragging');
    } else if (this.mode === 'scroll') {
      send({ t: 'sc', dx: 0, dy: 0, ph: 4, mph: 0 });
      const v = this.vel.get();
      startMomentum(v.x, v.y);
    } else if (!this.mode && !cancelled && dt < 320 && this.moved < 10) {
      if (this.maxN === 1) {
        const now = performance.now();
        const n = now - this.lastTap.t < 330 ? Math.min(this.lastTap.n + 1, 3) : 1;
        this.lastTap = { t: now, n };
        click(0, n);
        haptic();
        return;
      }
      if (this.maxN === 2 && !this.moved2) { click(1, 1); haptic(); }
    }
    this.lastTap = { t: 0, n: 0 };
  }
}

/// Touching the screen itself: tap clicks there, drag scrolls, hold then drag drags, two fingers pinch-zoom or scroll.
class DirectTouch {
  constructor(node) {
    this.node = node;
    this.pts = new Map();
    this.lastTap = { t: 0, n: 0, x: 0, y: 0 };
    node.addEventListener('pointerdown', (e) => this.down(e));
    node.addEventListener('pointermove', (e) => this.move(e));
    node.addEventListener('pointerup', (e) => this.up(e));
    node.addEventListener('pointercancel', (e) => this.up(e, true));
  }

  down(e) {
    e.preventDefault();
    this.node.setPointerCapture?.(e.pointerId);
    stopMomentum();
    if (this.pts.size === 0) {
      this.mode = null; this.maxN = 0; this.moved = 0; this.moved2 = false; this.vel = new Velocity(); this.multi = new MultiFinger();
      this.t0 = performance.now();
      this.start = { x: e.clientX, y: e.clientY };
      clearTimeout(this.hold);
      this.hold = setTimeout(() => {
        if (this.pts.size === 1 && this.moved < 8 && !this.mode) {
          this.mode = 'drag';
          const n = view.toNorm(this.start.x, this.start.y);
          send({ t: 'ma', x: n.x, y: n.y }); view.predictAbs(n.x, n.y);
          withMods(() => send({ t: 'btn', b: 0, d: true, n: 1 }));
          haptic('medium');
        }
      }, 420);
    }
    this.pts.set(e.pointerId, { x: e.clientX, y: e.clientY });
    this.maxN = Math.max(this.maxN, this.pts.size);
    if (this.pts.size === 2) {
      clearTimeout(this.hold);
      if (this.mode === 'scroll') { send({ t: 'sc', dx: 0, dy: 0, ph: 4, mph: 0 }); }
      if (this.mode !== 'drag') this.mode = null;
      const pts = [...this.pts.values()];
      this.t2 = performance.now();
      this.c0 = centroid(pts); this.cLast = this.c0; this.d0 = spread(pts); this.dLast = this.d0;
    }
    if (this.pts.size >= 3 && this.mode !== 'drag') {
      if (this.mode === 'scroll2') send({ t: 'sc', dx: 0, dy: 0, ph: 4, mph: 0 });
      this.mode = 'multi';
      this.multi.begin(this.pts);
    }
  }

  move(e) {
    const p = this.pts.get(e.pointerId);
    if (!p) return;
    const dx = e.clientX - p.x, dy = e.clientY - p.y;
    p.x = e.clientX; p.y = e.clientY;
    const n = this.pts.size;
    if (n === 1 && this.maxN === 1) {
      this.moved += Math.hypot(dx, dy);
      if (!this.mode && this.moved > 8 && performance.now() - this.t0 > LANDING_MS) { clearTimeout(this.hold); this.mode = view.zoomed() ? 'pan' : 'scroll'; this.scrollStarted = false; }
      if (this.mode === 'drag') {
        const q = view.toNorm(e.clientX, e.clientY);
        send({ t: 'ma', x: q.x, y: q.y }); view.predictAbs(q.x, q.y);
      } else if (this.mode === 'pan') {
        view.panBy(dx, dy);
      } else if (this.mode === 'scroll') {
        const k = view.pointsPerPx() * prefs.scrollSpeed;
        this.vel.add(dx * k, dy * k);
        send({ t: 'sc', dx: dx * k, dy: dy * k, ph: this.scrollStarted ? 2 : 1, mph: 0 });
        this.scrollStarted = true;
      }
      return;
    }
    if (this.mode === 'multi') { this.multi.move(this.pts); return; }
    if (n === 2) {
      const pts = [...this.pts.values()];
      const c = centroid(pts), d = spread(pts);
      if (Math.hypot(c.x - this.c0.x, c.y - this.c0.y) > 8) this.moved2 = true; // moved: not a two-finger tap
      if (!this.mode) {
        if (this.d0 > 0 && Math.abs(d / this.d0 - 1) > 0.07) this.mode = 'pinch';
        else if (Math.hypot(c.x - this.c0.x, c.y - this.c0.y) > 8 && performance.now() - this.t2 > LANDING_MS) { this.mode = 'scroll2'; this.scrollStarted = false; }
      }
      if (this.mode === 'pinch') {
        view.zoomAt(d / (this.dLast || d), c.x, c.y);
        view.panBy(c.x - this.cLast.x, c.y - this.cLast.y);
      } else if (this.mode === 'scroll2') {
        const k = view.pointsPerPx() * prefs.scrollSpeed;
        const sdx = (c.x - this.cLast.x) * k, sdy = (c.y - this.cLast.y) * k;
        this.vel.add(sdx, sdy);
        send({ t: 'sc', dx: sdx, dy: sdy, ph: this.scrollStarted ? 2 : 1, mph: 0 });
        this.scrollStarted = true;
      }
      this.dLast = d; this.cLast = c;
    }
  }

  up(e, cancelled = false) {
    if (!this.pts.has(e.pointerId)) return;
    this.pts.delete(e.pointerId);
    if (this.pts.size > 0) return;
    clearTimeout(this.hold);
    const dt = performance.now() - this.t0;
    if (this.mode === 'multi') { this.multi.end(); return; }
    if (this.mode === 'drag') { send({ t: 'btn', b: 0, d: false, n: 1 }); return; }
    if (this.mode === 'scroll' || this.mode === 'scroll2') {
      send({ t: 'sc', dx: 0, dy: 0, ph: 4, mph: 0 });
      const v = this.vel.get();
      startMomentum(v.x, v.y);
      return;
    }
    if (this.mode || cancelled || dt > 380) return;
    const q = view.toNorm(this.start.x, this.start.y);
    if (!q.inside) return;
    if (this.maxN === 2) { if (!this.moved2) { click(1, 1, q); haptic(); } return; }
    const now = performance.now();
    const near = Math.hypot(this.start.x - this.lastTap.x, this.start.y - this.lastTap.y) < 28;
    const n = now - this.lastTap.t < 360 && near ? Math.min(this.lastTap.n + 1, 3) : 1;
    this.lastTap = { t: now, n, x: this.start.x, y: this.start.y };
    click(0, n, q);
    haptic();
  }
}

class StageInput {
  constructor(node) {
    // Both recognizers listen; only the one for the current mode acts.
    this.direct = new DirectTouch(el('div'));
    this.pad = new Trackpad(el('div'), { pinchZoomsView: true });
    for (const type of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel']) {
      node.addEventListener(type, (e) => {
        if (e.target.closest('button') || e.target.closest('#remotePad')) return;
        const r = prefs.mode === 'pointer' ? this.pad : this.direct;
        r.node = node;
        ({ pointerdown: r.down, pointermove: r.move, pointerup: r.up, pointercancel: (ev) => r.up(ev, true) })[type].call(r, e);
      });
    }
  }
}

// ---------------------------------------------------------------------------------------------
// Type box

const live = { on: false, sent: '' };
let fillBox = () => {};  // puts text in the Type box (set up with the box)
const SENTINEL = '\u200B';

function composeInit() {
  const ta = $('#composeText');
  const liveBtn = $('#btnLive');

  const clearBtn = $('#btnClear');
  clearBtn.innerHTML = icon('close');
  const showClear = () => clearBtn.classList.toggle('hidden', !ta.value.replace(SENTINEL, '').length);
  clearBtn.addEventListener('mousedown', (e) => e.preventDefault()); // keep the phone keyboard open
  clearBtn.addEventListener('click', () => { haptic(); clearBox(); ta.focus(); });

  // Android keyboards sometimes put back the word they were still working on right after the box is
  // cleared, so the sent text seems to stay. Anything that reappears just after sending is cleared again.
  let justSent = '', justSentAt = 0;
  fillBox = (s) => { justSent = ''; ta.value = s; showClear(); ta.focus(); };
  function clearBox() {
    if (live.on) resetLive(); else ta.value = '';
    justSent = ''; showClear();
  }

  // Send types the text and presses Return (a message goes out in one tap); Type only types it, for a document or
  // a search box. With the box empty, Send just presses Return.
  const sendBox = (ret = true) => {
    // Pasted text often ends in a line break, and its lines would each press Return: the end is trimmed, and the
    // Mac types the breaks inside as Shift-Return (a new line, not "send", in chat apps).
    const s = ta.value.replace(/\r\n?/g, '\n').replace(/\s+$/, '');
    if (!s.trim()) { ta.value = ''; showClear(); if (ret) sendKey(CODES.return); return; }
    send({ t: 'text', s, ret, soft: true });
    remember(s);
    ta.value = '';
    justSent = s; justSentAt = Date.now();
    showClear();
    haptic();
  };
  $('#btnSend').addEventListener('click', () => (live.on ? sendKey(CODES.return) : sendBox(true)));
  $('#btnType').addEventListener('click', () => sendBox(false));
  // Tapping either button leaves the phone's keyboard up, ready for the next message.
  for (const b of [$('#btnSend'), $('#btnType')]) b.addEventListener('mousedown', (e) => e.preventDefault());

  liveBtn.addEventListener('click', () => {
    live.on = !live.on;
    liveBtn.setAttribute('aria-pressed', live.on);
    ta.classList.toggle('live', live.on);
    ta.placeholder = live.on ? 'Typing goes straight to the Mac' : 'Type or dictate here, then Send';
    $('#btnSend').textContent = live.on ? 'Return' : 'Send';
    $('#btnType').classList.toggle('hidden', live.on);
    resetLive();
    ta.focus();
  });

  let shiftEnterAt = 0;
  ta.addEventListener('keydown', (e) => {
    if (e.key === 'Enter' && e.shiftKey) shiftEnterAt = Date.now();
    if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
      e.preventDefault();
      if (live.on) { flushLive(); sendKey(CODES.return); resetLive(); } else sendBox();
    } else if (live.on && e.key === 'Tab') { e.preventDefault(); sendKey(CODES.tab); }
    else if (live.on && ['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Escape'].includes(e.key)) {
      e.preventDefault();
      sendKey(CODES[{ ArrowLeft: 'left', ArrowRight: 'right', ArrowUp: 'up', ArrowDown: 'down', Escape: 'esc' }[e.key]]);
    }
  });
  ta.addEventListener('input', (e) => {
    if (live.on) { flushLive(); showClear(); return; }
    // Return pressed while the keyboard was still mid-word arrives as a new line rather than a key.
    if (Date.now() - shiftEnterAt < 500) { showClear(); return; }
    if (e.inputType === 'insertLineBreak' || (e.inputType === 'insertText' && e.data === '\n') || (/^insert(Text|CompositionText)$/.test(e.inputType) && /\n$/.test(ta.value))) {
      sendBox(); return;
    }
    const v = ta.value.trim();
    if (justSent && Date.now() - justSentAt < 1500 && v && justSent.includes(v)) { ta.value = ''; justSent = ''; }
    showClear();
  });
  ta.addEventListener('compositionend', () => { if (live.on) flushLive(); });
  // Lets the layout give the Type box room while it has the keyboard (see #app.typing in app.css).
  ta.addEventListener('focus', () => { $('#app').classList.add('typing'); keyboardCheck(); });
  ta.addEventListener('blur', () => { $('#app').classList.remove('typing'); keyboardCheck(); });
  // Whether the phone's keyboard is really up: the visible page is much shorter than this orientation's full
  // height. Focus alone isn't enough, since closing the keyboard with Back leaves the box focused.
  const tallest = { land: 0, port: 0 };
  const keyboardCheck = () => {
    const h = window.visualViewport?.height ?? innerHeight;
    const k = innerWidth > innerHeight ? 'land' : 'port';
    tallest[k] = Math.max(tallest[k], h);
    const up = document.activeElement === ta && h < tallest[k] * 0.8;
    $('#app').classList.toggle('kb', up);
  };
  window.visualViewport?.addEventListener('resize', keyboardCheck);
  addEventListener('resize', keyboardCheck);
  keyboardCheck();

  initMic(ta, () => live.on, showClear);

  function resetLive() {
    live.sent = '';
    ta.value = live.on ? SENTINEL : '';
  }

  // Sends only the difference since last time: backspaces for what changed, then the new text.
  // This copes with autocorrect, predictive text and dictation rewriting words.
  function flushLive() {
    let v = ta.value;
    let extraBs = 0;
    if (!v.startsWith(SENTINEL)) { extraBs = live.sent.length === 0 ? 1 : 0; v = v.replace(SENTINEL, ''); } else v = v.slice(1);
    const old = live.sent;
    let p = 0;
    while (p < old.length && p < v.length && old[p] === v[p]) p++;
    const bs = [...old.slice(p)].length + extraBs;
    const add = v.slice(p);
    if (bs) send({ t: 'bs', n: bs });
    // A single line break is the Enter key; breaks inside a pasted chunk are new lines, not "send".
    if (add) send({ t: 'text', s: add, soft: add.length > 1 });
    live.sent = v;
    if (!ta.value.startsWith(SENTINEL) || live.sent.length > 400) {
      if (live.sent.length > 400) live.sent = '';
      ta.value = SENTINEL + live.sent;
      ta.setSelectionRange(ta.value.length, ta.value.length);
    }
  }
}

// Dictation with the browser's own speech recognition. Unlike the phone keyboard's mic, which gives up
// after a pause, this keeps listening (restarting itself) until the mic button is tapped again.
// Phones end a recognition session by themselves (after a pause, or about a minute), sometimes before
// marking the last words final: those words are kept, not dropped. Some phones also repeat results they
// already finalized, so each one is added once. "Listening…" shows once the phone says it's listening (or
// after a moment, for phones that never say), so the first words aren't lost while it starts.
function initMic(ta, isLive, changed) {
  const SR = window.SpeechRecognition || window.webkitSpeechRecognition;
  const btn = $('#btnMic'), status = $('#micStatus');
  if (!SR) return;
  btn.classList.remove('hidden');
  btn.innerHTML = icon('mic');
  let rec = null, wanted = false, quickEnds = 0;

  const setUI = (state) => {   // 'off' | 'starting' | 'on'
    btn.setAttribute('aria-pressed', state !== 'off');
    btn.classList.toggle('starting', state === 'starting');
    status.classList.toggle('hidden', state === 'off');
    if (state === 'starting') status.textContent = 'Starting… speak when it says Listening';
    if (state === 'on') status.textContent = 'Listening…';
  };
  const addText = (text) => {
    text = text.trim();
    if (!text) return;
    if (isLive()) { send({ t: 'text', s: text + ' ' }); return; }
    const v = ta.value;
    ta.value = v + (v && !/\s$/.test(v) ? ' ' : '') + text;
    ta.scrollTop = ta.scrollHeight;
    changed();
  };
  const start = (first) => {
    const r = new SR();
    rec = r;
    const added = new Set();   // results already added, by position in this session
    let pending = '', heard = false, listening = false;
    const began = Date.now();
    r.continuous = true;
    r.interimResults = true;
    r.lang = navigator.language || 'en-US';
    const ready = () => {
      if (listening || rec !== r || !wanted) return;
      listening = true;
      if (first) { setUI('on'); haptic(); } else if (!pending) status.textContent = 'Listening…';
    };
    r.onstart = () => { r.reported = true; ready(); };
    r.onaudiostart = r.onstart;
    // Some phones (iPhone) don't always say when they start listening: assume they are after a moment,
    // rather than leaving "Starting…" up while nothing tells the user to talk.
    setTimeout(ready, first ? 1200 : 0);
    // Nothing at all from the phone: say so, and point to what works instead.
    if (first) setTimeout(() => {
      if (rec === r && wanted && !r.reported && !heard) {
        toast(/iPhone|iPad|Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 0
          ? "Not hearing you? Dictation may not work in Reach's home-screen app on iPhone. Use the mic on the iPhone keyboard, or open Reach in Safari."
          : "Not hearing you? Try the mic on the phone's keyboard instead.", { ms: 9000 });
      }
    }, 10000);
    r.onresult = (e) => {
      ready();
      heard = true;
      pending = '';
      for (let i = 0; i < e.results.length; i++) {
        const res = e.results[i];
        if (!res.isFinal) pending += res[0].transcript;
        else if (!added.has(i)) { added.add(i); addText(res[0].transcript); }
      }
      if (rec === r && wanted) status.textContent = pending.trim() || 'Listening…';
    };
    r.onerror = (e) => {
      if (e.error === 'not-allowed' || e.error === 'service-not-allowed' || e.error === 'audio-capture') {
        wanted = false;
        toast(e.error === 'audio-capture' ? 'No microphone available' : 'Allow the microphone for this page to dictate', { error: true });
      } else if (e.error === 'network') {
        wanted = false;
        toast('Dictation needs the internet on this phone', { error: true });
      }
    };
    r.onend = () => {
      // Words the phone heard but hadn't marked final when it stopped.
      if (pending.trim()) addText(pending);
      pending = '';
      if (rec !== r) return;
      // A phone that keeps ending at once (no microphone, recognizer unavailable) would otherwise restart forever.
      quickEnds = !heard && Date.now() - began < 1000 ? quickEnds + 1 : 0;
      if (wanted && !document.hidden && quickEnds < 5) {
        try { start(false); } catch { setTimeout(() => { if (wanted && rec === r) { try { start(false); } catch { stop(); } } }, 250); }
      } else {
        if (wanted && quickEnds >= 5) toast('Dictation keeps stopping on this phone. Try the keyboard\'s mic instead.', { error: true, ms: 6000 });
        wanted = false; rec = null; setUI('off');
      }
    };
    r.start();
  };
  const stop = () => { wanted = false; try { rec?.stop(); } catch {} setUI('off'); };
  btn.addEventListener('mousedown', (e) => e.preventDefault());
  btn.addEventListener('click', () => {
    haptic();
    if (wanted) { stop(); return; }
    wanted = true; quickEnds = 0;
    setUI('starting');
    try { start(true); } catch { wanted = false; setUI('off'); toast('Dictation couldn\'t start', { error: true }); }
  });
  document.addEventListener('visibilitychange', () => { if (document.hidden && wanted) stop(); });
  on('panel', (name) => { if (name !== 'compose' && wanted) stop(); });
}

function remember(s) {
  prefs.history = [s, ...prefs.history.filter((h) => h !== s)].slice(0, 100);
  savePrefs();
}

/// A History entry goes back into the Type box, to Send or Type again (or change first).
export function resendHistory(s) {
  if (live.on) { send({ t: 'text', s, soft: true }); return; }  // Live types as it goes: straight to the Mac
  if ($('#compose').classList.contains('hidden')) setPanel('compose');
  fillBox(s);
}

// ---------------------------------------------------------------------------------------------
// Panels

// Phones on their side: the controls live in a column beside the screen, so a panel is always shown.
const landscape = matchMedia('(orientation: landscape) and (max-height: 520px)');
landscape.addEventListener('change', () => { if (landscape.matches && prefs.panel === 'none') setPanel('trackpad'); });

export function setPanel(name) {
  const same = !landscape.matches && prefs.panel === name && !$('#' + name).classList.contains('hidden');
  for (const p of ['trackpad', 'keyboard', 'compose']) $('#' + p).classList.toggle('hidden', same || p !== name);
  document.querySelectorAll('#tabs [data-tab]').forEach((t) => t.classList.toggle('active', !same && t.dataset.tab === name));
  prefs.panel = same ? 'none' : name;
  savePrefs();
  if (name === 'keyboard' && !keyboardBuilt) buildKeyboard();
  if (name === 'compose' && !same) setTimeout(() => $('#composeText').focus(), 50);
  if (name !== 'compose' || same) $('#composeText').blur();
  document.getElementById('app').dataset.panel = prefs.panel;
  emit('panel', prefs.panel);
  emit('layout');
}

export function initControls() {
  new Trackpad($('#trackpad'));
  new StageInput($('#stage'));
  composeInit();
  renderToolbar();
  document.querySelectorAll('#tabs [data-tab]').forEach((t) => t.addEventListener('click', () => { haptic(); setPanel(t.dataset.tab); }));
  const start = prefs.panel === 'none' ? 'trackpad' : prefs.panel;
  prefs.panel = '';
  setPanel(start);
  // Let go of everything if the page goes to the background mid-gesture.
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) { stopMomentum(); for (const m of MODS) mod[m] = 0; refreshMods(); send({ t: 'release' }); }
  });
}

export { app };
