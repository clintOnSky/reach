// Shared state, the socket send, preferences, haptics, toasts and icons.

export const app = {
  ws: null,
  live: false,          // signed in and receiving
  mac: '',
  displays: [],
  displayId: 0,
  control: true,
  accessibility: true,
  locked: false,
  passwordSaved: false,
  soundAllowed: true,
  front: { id: '', name: '' }, // the app in front on the Mac
  rtt: 0,
};

const DEFAULTS = {
  mode: 'direct',          // screen touches: 'direct' (tap where you touch) or 'pointer' (screen acts as a trackpad)
  speed: 1.0,              // pointer speed
  scrollSpeed: 1.0,
  natural: true,           // natural scrolling on the trackpad
  haptics: true,
  quality: 'auto',
  sound: false,
  followPointer: true,
  swipe3: '',              // three fingers sideways: '' as the Mac's trackpad, 'pages' back/forward, 'spaces' desktops
  panel: 'trackpad',
  vdispScale: 1.5,
  toolbar: ['esc', 'tab', 'cmd', 'opt', 'ctrl', 'shift', 'left', 'up', 'down', 'right', 'copy', 'paste', 'undo', 'return'],
  shortcuts: [],           // [{label, combo, app?, appName?}]; with app, only while that app is in front
  history: [],
  paneH: 230,
  controlsSide: 'right',   // landscape: which side the controls column sits on
  remote: false,           // remote only: no screen or sound from the Mac, so protected video keeps playing there
  tv: null,                // TV mode: only the Mac's screen, worked with a TV remote. null until first decided (TVs turn it on)
  tvPicture: 'fit',        // TV mode: 'fit', 'zoom' or 'stretch'
  tvExtra: false,          // TV mode: the TV was last an extra display, so it becomes one again
  tvPins: [],              // TV mode: apps pinned to the front of the apps row (paths)
};

export const prefs = (() => {
  let saved = {};
  try { saved = JSON.parse(localStorage.getItem('reach.prefs') || '{}'); } catch {}
  return { ...DEFAULTS, ...saved };
})();

export function savePrefs() {
  try { localStorage.setItem('reach.prefs', JSON.stringify(prefs)); } catch {}
}

export const token = {
  get: () => localStorage.getItem('reach.token') || '',
  set: (t) => localStorage.setItem('reach.token', t),
  clear: () => localStorage.removeItem('reach.token'),
};

export function send(obj) {
  const ws = app.ws;
  if (ws && ws.readyState === 1) ws.send(JSON.stringify(obj));
}

// Tiny event bus between modules.
const bus = new EventTarget();
export const on = (name, fn) => bus.addEventListener(name, (e) => fn(e.detail));
export const emit = (name, detail) => bus.dispatchEvent(new CustomEvent(name, { detail }));

export const $ = (s, root = document) => root.querySelector(s);

export function el(tag, attrs = {}, ...kids) {
  const n = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') n.className = v;
    else if (k === 'html') n.innerHTML = v;
    else if (k.startsWith('on')) n.addEventListener(k.slice(2), v);
    else if (k === 'style' && typeof v === 'object') Object.assign(n.style, v);
    else n.setAttribute(k, v === true ? '' : v);
  }
  for (const k of kids.flat()) if (k != null && k !== false) n.append(k.nodeType ? k : document.createTextNode(String(k)));
  return n;
}

// Haptics: Android has vibrate(); iOS Safari 18+ ticks when a switch checkbox is toggled through its label.
let hapticLabel;
export function haptic(strength = 'light') {
  if (!prefs.haptics) return;
  if (navigator.vibrate) { navigator.vibrate(strength === 'heavy' ? 18 : strength === 'medium' ? 12 : 7); return; }
  if (!hapticLabel) {
    hapticLabel = el('label', { style: { display: 'none' } }, el('input', { type: 'checkbox', switch: true }));
    document.body.append(hapticLabel);
  }
  hapticLabel.click();
}

export function toast(msg, { action, onAction, error = false, ms = 2600 } = {}) {
  const box = $('#toasts');
  const t = el('div', { class: 'toast' + (error ? ' error' : '') }, el('span', {}, msg));
  if (action) t.append(el('button', { onclick: () => { onAction?.(); t.remove(); } }, action));
  box.append(t);
  while (box.children.length > 3) box.firstChild.remove();
  setTimeout(() => t.remove(), action ? Math.max(ms, 6000) : ms);
}

export function deviceName() {
  const ua = navigator.userAgent;
  if (/iPad/.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1)) return 'iPad';
  if (/iPhone/.test(ua)) return 'iPhone';
  if (/ReachTV/.test(ua)) return 'TV';
  if (/Android/.test(ua)) {
    const m = ua.match(/Android[^;]*;\s*([^;)]+?)(?:\s+Build|\))/);
    return m && m[1] && m[1] !== 'K' ? m[1].trim() : 'Android phone';
  }
  return 'Browser';
}

// Line icons, 24×24, drawn with the current text colour.
const P = {
  pad: '<rect x="3" y="5" width="18" height="14" rx="3"/><path d="M12 15v4"/>',
  kbd: '<rect x="2.5" y="6" width="19" height="12" rx="2.5"/><path d="M6 10h.01M9.5 10h.01M13 10h.01M16.5 10h.01M7 14h10"/>',
  type: '<path d="M4 7V5h16v2M12 5v14M9 19h6"/>',
  apps: '<rect x="4" y="4" width="6" height="6" rx="1.5"/><rect x="14" y="4" width="6" height="6" rx="1.5"/><rect x="4" y="14" width="6" height="6" rx="1.5"/><rect x="14" y="14" width="6" height="6" rx="1.5"/>',
  cmd: '<path d="M9 6a3 3 0 1 0-3 3h12a3 3 0 1 0-3-3v12a3 3 0 1 0 3-3H6a3 3 0 1 0 3 3z"/>',
  more: '<circle cx="5" cy="12" r="1.4"/><circle cx="12" cy="12" r="1.4"/><circle cx="19" cy="12" r="1.4"/>',
  soundOn: '<path d="M4 10v4h4l5 4V6L8 10z"/><path d="M16.5 8.5a5 5 0 0 1 0 7M19 6a8.5 8.5 0 0 1 0 12"/>',
  soundOff: '<path d="M4 10v4h4l5 4V6L8 10z"/><path d="M17 9.5l5 5M22 9.5l-5 5"/>',
  full: '<path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/>',
  unfull: '<path d="M9 4v5H4M15 4v5h5M9 20v-5H4M15 20v-5h5"/>',
  // A browser window: its bar pushed up and away / brought back.
  install: '<path d="M12 3v11m-4-4l4 4 4-4"/><path d="M5 15v3a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-3"/>',
  wide: '<rect x="3" y="7" width="18" height="13" rx="2"/><path d="M8 4h8M12 16v-5m-2.5 2.5L12 11l2.5 2.5"/>',
  unwide: '<rect x="3" y="7" width="18" height="13" rx="2"/><path d="M3 11h18M12 13.5v4m-2-2l2 2 2-2"/>',
  close: '<path d="M6 6l12 12M18 6L6 18"/>',
  mic: '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5.5 11a6.5 6.5 0 0 0 13 0M12 17.5V21"/>',
  swap: '<path d="M7 7h12m-3-3l3 3-3 3M17 17H5m3-3l-3 3 3 3"/>',
  fit: '<path d="M4 4l6 6M20 4l-6 6M4 20l6-6M20 20l-6-6"/>',
  fill: '<path d="M14 4h6v6M10 20H4v-6M20 4l-6 6M4 20l6-6"/>',
  lock: '<rect x="5" y="11" width="14" height="9" rx="2"/><path d="M8 11V8a4 4 0 0 1 8 0v3"/>',
  unlock: '<rect x="5" y="11" width="14" height="9" rx="2"/><path d="M8 11V8a4 4 0 0 1 7.5-2"/>',
  sleep: '<path d="M20 14.5A8 8 0 1 1 9.5 4a6.5 6.5 0 0 0 10.5 10.5z"/>',
  screenOff: '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M8 20h8M4 4l16 12"/>',
  sun: '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M2 12h2M20 12h2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/>',
  left: '<path d="M14 6l-6 6 6 6"/>', right: '<path d="M10 6l6 6-6 6"/>',
  up: '<path d="M6 14l6-6 6 6"/>', down: '<path d="M6 10l6 6 6-6"/>',
  winLeft: '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M12 5v14" /><path d="M3 5h9v14H3z" fill="currentColor" opacity=".35"/>',
  winRight: '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M12 5h9v14h-9z" fill="currentColor" opacity=".35"/>',
  winMax: '<rect x="3" y="5" width="18" height="14" rx="2" fill="currentColor" fill-opacity=".35"/>',
  winCenter: '<rect x="3" y="5" width="18" height="14" rx="2"/><rect x="7" y="8" width="10" height="8" rx="1" fill="currentColor" opacity=".35"/>',
  winNext: '<rect x="2" y="6" width="9" height="12" rx="1.5"/><rect x="13" y="6" width="9" height="12" rx="1.5"/><path d="M5 12h12m-3-3l3 3-3 3"/>',
  mission: '<rect x="3" y="4" width="8" height="6" rx="1"/><rect x="13" y="4" width="8" height="6" rx="1"/><rect x="3" y="14" width="8" height="6" rx="1"/><rect x="13" y="14" width="8" height="6" rx="1"/>',
  desktop: '<rect x="3" y="4" width="18" height="13" rx="2"/><path d="M8 20h8"/>',
  spaceL: '<rect x="8" y="5" width="13" height="14" rx="2"/><path d="M5 9l-3 3 3 3"/>',
  spaceR: '<rect x="3" y="5" width="13" height="14" rx="2"/><path d="M19 9l3 3-3 3"/>',
  search: '<circle cx="11" cy="11" r="6"/><path d="M20 20l-4.5-4.5"/>',
  shot: '<path d="M4 8V5h3M20 8V5h-3M4 16v3h3M20 16v3h-3"/><circle cx="12" cy="12" r="3"/>',
  display: '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M9 20h6M12 16v4"/>',
  phone: '<rect x="7" y="2.5" width="10" height="19" rx="2.5"/><path d="M11 18.5h2"/>',
  clip: '<rect x="6" y="4" width="12" height="17" rx="2"/><path d="M9 4V3h6v1"/><path d="M9 10h6M9 14h4"/>',
  file: '<path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z"/><path d="M14 3v5h5M12 17v-6m-3 3l3-3 3 3"/>',
  gear: '<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z"/>',
  mac: '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M2 20h20"/>',
  wifi: '<path d="M2 8.5a15 15 0 0 1 20 0M5 12a10 10 0 0 1 14 0M8.5 15.5a5 5 0 0 1 7 0"/><circle cx="12" cy="19" r="1"/>',
  warn: '<path d="M12 3l10 18H2z"/><path d="M12 10v5M12 18h.01"/>',
  play: '<path d="M7 5l12 7-12 7z"/>', next: '<path d="M5 5l9 7-9 7zM17 5v14"/>', prev: '<path d="M19 5l-9 7 9 7zM7 5v14"/>',
  volUp: '<path d="M4 10v4h4l5 4V6L8 10z"/><path d="M16.5 8.5a5 5 0 0 1 0 7"/>', volDown: '<path d="M4 10v4h4l5 4V6L8 10z"/>',
  mute: '<path d="M4 10v4h4l5 4V6L8 10z"/><path d="M17 9.5l5 5M22 9.5l-5 5"/>',
  briUp: '<circle cx="12" cy="12" r="3.5"/><path d="M12 3v2M12 19v2M3 12h2M19 12h2M5.6 5.6l1.4 1.4M17 17l1.4 1.4M5.6 18.4L7 17M17 7l1.4-1.4"/>',
  briDown: '<circle cx="12" cy="12" r="3.5"/><path d="M12 6v.01M12 18v.01M6 12h.01M18 12h.01"/>',
  launch: '<circle cx="6" cy="6" r="1.6"/><circle cx="12" cy="6" r="1.6"/><circle cx="18" cy="6" r="1.6"/><circle cx="6" cy="12" r="1.6"/><circle cx="12" cy="12" r="1.6"/><circle cx="18" cy="12" r="1.6"/><circle cx="6" cy="18" r="1.6"/><circle cx="12" cy="18" r="1.6"/><circle cx="18" cy="18" r="1.6"/>',
  history: '<path d="M3 12a9 9 0 1 0 3-6.7L3 8"/><path d="M3 3v5h5M12 7v5l3 2"/>',
  check: '<path d="M5 12l5 5 9-10"/>',
  remote: '<rect x="7" y="2.5" width="10" height="19" rx="3"/><circle cx="12" cy="8" r="2"/><path d="M10 13.5h4M10 16.5h4"/>',
  playPause: '<path d="M3.5 6l8 6-8 6z"/><path d="M15.5 6v12M20 6v12"/>',
  back: '<path d="M4.5 12a7.5 7.5 0 1 0 2.2-5.3"/><path d="M4.5 3.5v4h4"/><path d="M12.5 9.5L10 12l2.5 2.5M16 9.5L13.5 12l2.5 2.5"/>',
  fwd: '<path d="M19.5 12a7.5 7.5 0 1 1-2.2-5.3"/><path d="M19.5 3.5v4h-4"/><path d="M11.5 9.5L14 12l-2.5 2.5M8 9.5l2.5 2.5L8 14.5"/>',
  pointer: '<path d="M5 3l14 7.5-6.2 1.6L10 18.5z"/>',
  timer: '<circle cx="12" cy="13" r="8"/><path d="M12 9v4l2.5 2M9.5 2.5h5"/>',
  stretch: '<path d="M3 12h18M7 8l-4 4 4 4M17 8l4 4-4 4"/>',
  forceQuit: '<circle cx="12" cy="12" r="9"/><path d="M9 9l6 6M15 9l-6 6"/>',
};

export function icon(name) {
  const body = P[name] || '';
  return `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${body}</svg>`;
}
