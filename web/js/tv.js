// TV mode: the page shows only the Mac's screen, for a TV (or a spare tablet) used as a monitor.
// Nothing is touched on screen. OK on the remote brings up a bar of controls along the bottom, over the picture,
// moved through with the arrow keys; the remote's own play/pause and skip buttons go straight to the Mac.
// On top of the bar: a small menu above a button (screen, picture, sleep timer) and a row of the Mac's apps.
// Pointer mode, from the bar, makes the arrows move the Mac's pointer. Back closes whichever is on top.
import { app, prefs, savePrefs, send, toast, $, el, icon, on, emit } from './core.js';
import * as view from './view.js';
import { toggleSound, appsData } from './sheets.js';

// Android TV, Google TV, Fire TV, and TVs' own browsers name themselves; an Android device with no touchscreen is a box.
const looksLikeTV = () => /Android ?TV|GoogleTV|BRAVIA|SmartTV|SMART-TV|AFT[A-Z]|Tizen|Web0S|CrKey|HbbTV|; ?TV;/i.test(navigator.userAgent)
  || (/Android/.test(navigator.userAgent) && navigator.maxTouchPoints === 0);

export const tvOn = () => prefs.tv === true;

const BAR_HIDES_AFTER = 8000;
const HOLD_MS = 550;

let root = null;         // everything TV mode draws, laid out for a 960-wide screen and scaled to the real one
let bar = null;          // the controls bar, while it's up
let pop = null;          // a small menu above a bar button: { box, kind }
let appsOpen = false;
let pointer = false;
let hint = null, badge = null, card = null;
let hideTimer = 0;
let pressed = null;      // OK held on a bar button: { el, at, held }
let ignorePop = false;
let sleepAt = 0;         // when the Mac's sleep timer goes off (this page's clock), or 0
let extraTried = false;  // the extra display was asked for on this connection
let warned = false;
let lastStep = 0;        // when a held arrow last moved the focus

// Pointer mode's state.
const held = new Set();
let okAt = 0, okHeld = false;
let loop = 0, moveStart = 0, lastFrame = 0;

export function initTV() {
  if (prefs.tv == null) { prefs.tv = looksLikeTV(); savePrefs(); }
  root = el('div', { id: 'tvui', class: 'hidden' });
  $('#app').append(root);
  fitToScreen();
  addEventListener('resize', fitToScreen);
  addEventListener('keydown', onKey, true);
  addEventListener('keyup', onKeyUp, true);
  addEventListener('blur', () => { held.clear(); pressed = null; okAt = 0; });
  // On a touchscreen in TV mode (a spare tablet), touching the picture brings up the controls instead of clicking the Mac.
  for (const t of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel', 'wheel']) {
    addEventListener(t, (e) => {
      if (!tvOn() || !e.target.closest?.('#stage')) return;
      e.stopPropagation(); e.preventDefault();
      if (t !== 'pointerdown') return;
      if (bar && !prefs.remote) hideBar(); else if (app.live) showBar();
    }, { capture: true, passive: false });
  }
  addEventListener('popstate', () => {
    if (ignorePop) { ignorePop = false; return; }
    if (!history.state?.reachTV && anyLayer()) { closeTop(); syncHistory(); }
  });
  if ('mediaSession' in navigator) {
    const set = (a, fn) => { try { navigator.mediaSession.setActionHandler(a, () => { if (tvOn()) fn(); }); } catch {} };
    set('play', () => media('play')); set('pause', () => media('play'));
    set('nexttrack', () => media('next')); set('previoustrack', () => media('prev'));
    set('seekforward', () => key(124)); set('seekbackward', () => key(123));
  }
  on('apps', () => {
    if (!appsOpen) return;
    const waiting = !bar.querySelector('.tv-app');
    renderBar();
    // The row was still loading: go into it now.
    if (waiting && document.activeElement?.dataset?.id === 'apps') bar.querySelector('.tv-app')?.focus({ preventScroll: true });
  });
  on('icons', () => { if (appsOpen) fillIcons(); });
  setInterval(renderSleep, 20000);
  apply();
}

export function setTV(on) {
  prefs.tv = on;
  savePrefs();
  apply();
  emit('remote');
}

/// TV mode draws for a 960-wide screen (what most TV browsers report) and is scaled to fit this one.
function fitToScreen() {
  const k = innerWidth / 960;
  root.style.transform = `scale(${k})`;
  root.style.height = innerHeight / k + 'px';
}

let wasOn = false;
function apply() {
  const on = tvOn();
  const leaving = wasOn && !on;
  wasOn = on;
  $('#app').classList.toggle('tv', on);
  document.documentElement.classList.toggle('tv-boot', on);
  $('#app').classList.toggle('tv-remote', on && !!prefs.remote);
  root.classList.toggle('hidden', !on);
  if (!on) {
    hideBar(); stopPointer(); hint?.remove(); hint = null;
    if (leaving) view.setPicture('fit');
  } else {
    view.setPicture(prefs.remote ? 'fit' : prefs.tvPicture);
    if (prefs.remote) { if (app.live) showBar(); } else if (!bar) showHint();
  }
  renderCard(); renderSleep();
  view.layout();
}

// A note at the start, so a first-time viewer knows what OK does. It fades after a few seconds.
function showHint() {
  hint?.remove();
  hint = el('div', { class: 'tv-hint' }, 'Press OK on the remote for controls');
  root.append(hint);
  setTimeout(() => hint?.classList.add('gone'), 5000);
}

// ---- Sending ----

function blocked() {
  if (app.control) return false;
  if (!warned) { toast('Control is turned off on the Mac, so the remote can\'t play or pause. Turn on "Let devices control this Mac" in Reach\'s menu.', { ms: 6000 }); warned = true; }
  return true;
}
const media = (k) => { if (!blocked()) send({ t: 'media', k }); };
const key = (code, mods = []) => { if (!blocked()) send({ t: 'key', code, mods }); };

// ---- Remote keys ----

// Media keys by name, and by the numbers some TVs send instead.
const MEDIA_KEYS = {
  MediaPlayPause: () => media('play'), MediaPlay: () => media('play'), MediaPause: () => media('play'), MediaStop: () => media('play'),
  MediaTrackNext: () => media('next'), MediaTrackPrevious: () => media('prev'),
  MediaFastForward: () => key(124), MediaRewind: () => key(123),
};
const MEDIA_CODES = { 179: 'MediaPlayPause', 415: 'MediaPlay', 19: 'MediaPause', 413: 'MediaStop', 176: 'MediaTrackNext', 177: 'MediaTrackPrevious', 417: 'MediaFastForward', 228: 'MediaFastForward', 412: 'MediaRewind', 227: 'MediaRewind' };
const ARROWS = { ArrowLeft: 123, ArrowRight: 124, ArrowDown: 125, ArrowUp: 126 };
const isOK = (e) => e.key === 'Enter' || e.keyCode === 23 || e.key === ' ';
// Back, where a TV browser sends it as a key instead of going back in history (LG: 461, Samsung: 10009).
const isBack = (e) => e.key === 'Escape' || e.key === 'GoBack' || e.key === 'BrowserBack' || e.keyCode === 461 || e.keyCode === 10009;
const stop = (e) => { e.preventDefault(); e.stopPropagation(); };

function onKey(e) {
  if (!tvOn()) return;
  const name = MEDIA_KEYS[e.key] ? e.key : MEDIA_CODES[e.keyCode];
  if (name) { stop(e); if (!e.repeat || name.includes('Fast') || name.includes('Rewind')) MEDIA_KEYS[name](); return; }

  // The pairing card: the arrows move between its buttons, and OK works as usual.
  if (!$('#overlay').classList.contains('hidden') && !bar) {
    if (ARROWS[e.key]) { stop(e); moveFocus($('#overlay'), e.key); }
    return;
  }
  if (isBack(e)) {
    if (!anyLayer()) return;
    stop(e);
    if (e.repeat) return;
    if (history.state?.reachTV) history.back(); else closeTop();
    return;
  }
  if (bar) {
    poke();
    if (ARROWS[e.key]) {
      stop(e);
      // Held: one step every 90 ms, so the row keeps up instead of the focus running off past what's shown.
      if (e.repeat && performance.now() - lastStep < 90) return;
      lastStep = performance.now();
      moveFocus(pop ? pop.box : bar, e.key, e.repeat);
      return;
    }
    if (isOK(e)) { stop(e); okDown(e); }
    return;
  }
  if (pointer) { pointerKey(e, true); return; }
  if (!app.live) return;
  if (isOK(e) || e.key === 'ContextMenu') { stop(e); if (!e.repeat) showBar(); return; }
  // With nothing up, the arrows are the Mac's: in most video players ← → skip and ↑ ↓ change the volume.
  if (ARROWS[e.key]) { stop(e); key(ARROWS[e.key]); }
}

function onKeyUp(e) {
  if (!tvOn()) return;
  if (bar) { if (isOK(e)) { stop(e); okUp(); } return; }
  if (pointer) pointerKey(e, false);
}

// OK on a bar button clicks it when OK comes up, so the press that brought the bar up doesn't also press a button.
// Holding OK does the button's hold action (pin an app); on volume and skip it keeps going while held.
function okDown(e) {
  const target = document.activeElement;
  if (!target || !(bar?.contains(target) || pop?.box.contains(target))) return;
  if (!e.repeat) {
    pressed = { el: target, at: performance.now(), held: false };
    if (target.dataset.repeat) target.click();
    return;
  }
  if (!pressed || pressed.el !== target) return;
  if (target.dataset.repeat) { target.click(); return; }
  if (!pressed.held && target.onhold && performance.now() - pressed.at > HOLD_MS) { pressed.held = true; target.onhold(); }
}

function okUp() {
  const p = pressed;
  pressed = null;
  if (!p || p.held || p.el.dataset.repeat || p.el !== document.activeElement) return;
  p.el.click();
}

// Moves focus to the nearest button in the arrow's direction.
function moveFocus(box, dir, held = false) {
  const cur0 = document.activeElement;
  // In the apps row, left and right go to the next app along, wherever the row has scrolled to.
  if (cur0?.classList.contains('tv-app') && (dir === 'ArrowLeft' || dir === 'ArrowRight')) {
    const next = dir === 'ArrowLeft' ? cur0.previousElementSibling : cur0.nextElementSibling;
    if (next?.classList.contains('tv-app')) {
      next.focus({ preventScroll: true });
      next.scrollIntoView({ block: 'nearest', inline: 'center', behavior: held ? 'auto' : 'smooth' });
      fillIcons();
    }
    return;
  }
  const items = [...box.querySelectorAll('button, input')].filter((b) => b.offsetParent && !b.disabled);
  if (!items.length) return;
  const cur = document.activeElement;
  if (!items.includes(cur)) { items[0].focus(); return; }
  const r = cur.getBoundingClientRect(), cx = r.left + r.width / 2, cy = r.top + r.height / 2;
  let best = null, bestD = Infinity;
  for (const b of items) {
    if (b === cur) continue;
    const q = b.getBoundingClientRect();
    // Only buttons wholly past this one's edge count: one just below isn't "to the right".
    const along = { ArrowLeft: r.left - q.right, ArrowRight: q.left - r.right, ArrowUp: r.top - q.bottom, ArrowDown: q.top - r.bottom }[dir];
    if (along < -2) continue;
    const across = dir === 'ArrowLeft' || dir === 'ArrowRight' ? Math.abs(q.top + q.height / 2 - cy) : Math.abs(q.left + q.width / 2 - cx);
    const d = Math.max(along, 0) + across * 2;
    if (d < bestD) { bestD = d; best = b; }
  }
  if (!best) return;
  best.focus({ preventScroll: true });
  if (best.closest('.tv-apps')) { best.scrollIntoView({ block: 'nearest', inline: 'center', behavior: 'smooth' }); fillIcons(); }
}

// ---- Layers and Back ----

const anyLayer = () => !!(bar || pointer);

function closeTop() {
  if (pop) closePop();
  else if (appsOpen) { appsOpen = false; renderBar(); bar.querySelector('[data-id="apps"]')?.focus(); }
  else if (bar) hideBar();
  else if (pointer) stopPointer();
}

/// Keeps one history entry while anything is up, so the remote's Back closes it instead of leaving the page.
function syncHistory() {
  if (anyLayer() && !history.state?.reachTV) history.pushState({ reachTV: 1 }, '');
  else if (!anyLayer() && history.state?.reachTV) { ignorePop = true; history.back(); }
}

/// A key was pressed: the bar stays a while longer. In remote mode there's no picture to see, so it stays.
function poke() {
  clearTimeout(hideTimer);
  if (bar && !prefs.remote) hideTimer = setTimeout(hideBar, appsOpen || pop ? BAR_HIDES_AFTER * 2 : BAR_HIDES_AFTER);
}

// ---- The bar ----

function showBar() {
  hint?.remove(); hint = null;
  if (pointer) stopPointer(false);
  // Full screen needs a button press, and this is the first one the page is sure to get.
  if (!document.fullscreenElement) { try { document.documentElement.requestFullscreen?.({ navigationUI: 'hide' })?.catch?.(() => {}); } catch {} }
  if (!bar) {
    bar = el('div', { class: 'tv-bar', role: 'dialog', 'aria-label': 'Controls' });
    root.append(el('div', { class: 'tv-scrim' }), bar);
  }
  renderBar();
  bar.querySelector('[data-id="play"]')?.focus();
  poke();
  syncHistory();
}

function hideBar() {
  if (!bar) return;
  clearTimeout(hideTimer);
  closePop(false);
  appsOpen = false;
  pressed = null;
  bar.remove(); bar = null;
  root.querySelector('.tv-scrim')?.remove();
  document.activeElement?.blur?.();
  syncHistory();
}

/// The Mac's state changed (another display, sound, the sleep timer): show it.
export function tvWelcome(m) {
  if (typeof m?.sleepIn === 'number') sleepAt = m.sleepIn > 0 ? Date.now() + m.sleepIn * 1000 : 0;
  renderSleep();
  if (m) restoreExtra(m.displays || []);
  if (tvOn() && prefs.remote && !bar) showBar();
  else if (bar) renderBar();
}

export function tvDisconnected() { extraTried = false; }

export function onSleepTimer(m) {
  sleepAt = m.in > 0 ? Date.now() + m.in * 1000 : 0;
  renderSleep();
  if (bar) renderBar();
  toast(sleepAt ? `The Mac will sleep in ${minsLeft()} min` : 'Sleep timer off');
}

function renderBar() {
  if (!bar) return;
  const keep = document.activeElement?.dataset?.id;
  const remote = !!prefs.remote;
  const round = (id, ic, label, act, { big = false, repeat = false } = {}) => {
    const b = el('button', { class: 'tv-round' + (big ? ' big' : ''), 'data-id': id, 'aria-label': label, onclick: () => { act(); poke(); } },
      el('span', { class: 'c' }), el('span', { class: 'l' }, label));
    b.firstChild.innerHTML = icon(ic);
    if (repeat) b.dataset.repeat = '1';
    return b;
  };
  const pill = (id, ic, label, act, { on = false, menu = false } = {}) => {
    const b = el('button', { class: 'tv-pill' + (on ? ' on' : ''), 'data-id': id, onclick: () => { act(b); poke(); } });
    b.innerHTML = icon(ic) + `<span>${label}</span>` + (menu ? '<i>▴</i>' : '');
    return b;
  };
  const gap = () => el('div', { class: 'tv-gap' });
  const pic = prefs.tvPicture;

  const top = el('div', { class: 'tv-top' }, el('span', { class: 'tv-dot' }), el('span', {}, app.mac || 'Reach'),
    el('span', { class: 'tv-help' }, appsOpen ? 'Hold OK on an app to pin it · Back hides this' : 'Back hides this'));
  const row1 = el('div', { class: 'tv-row1' },
    ...(remote ? [] : [round('pointer', 'pointer', 'Pointer', startPointer)]),
    round('apps', 'apps', 'Apps', toggleApps),
    gap(),
    round('prev', 'prev', 'Previous', () => media('prev')),
    round('back', 'back', 'Rewind', () => key(123), { repeat: true }),
    round('play', 'playPause', 'Play/Pause', () => media('play'), { big: true }),
    round('fwd', 'fwd', 'Forward', () => key(124), { repeat: true }),
    round('next', 'next', 'Next', () => media('next')),
    gap(),
    round('voldown', 'volDown', 'Vol −', () => media('voldown'), { repeat: true }),
    round('mute', 'mute', 'Mute', () => media('mute')),
    round('volup', 'volUp', 'Vol +', () => media('volup'), { repeat: true }));
  const sleep = pill('sleep', 'timer', sleepAt ? `Sleep · ${minsLeft()} min` : 'Sleep timer', (b) => openPop('sleep', b), { on: !!sleepAt, menu: true });
  const exit = pill('exit', 'close', 'Exit TV mode', () => { setTV(false); toast('TV mode off. Turn it back on in More › Settings.'); });
  const row2 = el('div', { class: 'tv-row2' },
    pill('space', 'play', 'Space', () => key(49)), pill('esc', 'close', 'Esc', () => key(53)), pill('full', 'full', 'Full screen', () => key(3, ['ctrl', 'cmd'])),
    el('div', { class: 'tv-sep' }),
    ...(remote
      ? [pill('show', 'display', 'Exit Remote', () => setRemote(false)), sleep, exit]
      : [pill('screen', 'display', 'Screen', (b) => openPop('screen', b), { menu: true }),
        pill('picture', pic === 'zoom' ? 'fill' : pic === 'stretch' ? 'stretch' : 'fit', pic === 'zoom' ? 'Zoom' : pic === 'stretch' ? 'Stretch' : 'Fit', (b) => openPop('picture', b), { menu: true }),
        pill('sound', prefs.sound ? 'soundOn' : 'soundOff', 'Sound on TV', async () => { await toggleSound(); renderBar(); }, { on: prefs.sound }),
        pill('remote', 'remote', 'Remote', () => setRemote(true)),
        sleep, exit]));
  bar.replaceChildren(top, ...(appsOpen ? [appStrip()] : []), row1, row2);
  if (pop) bar.querySelector(`[data-id="${pop.kind}"]`)?.classList.add('open');
  if (keep && !pop) bar.querySelector(`[data-id="${CSS.escape(keep)}"]`)?.focus({ preventScroll: true });
}

// ---- Apps ----

function toggleApps() {
  appsOpen = !appsOpen;
  if (appsOpen) send({ t: 'apps' });
  renderBar();
  if (appsOpen) bar.querySelector('.tv-app')?.focus({ preventScroll: true });
}

function appStrip() {
  const { list } = appsData();
  const pins = prefs.tvPins;
  // Pinned apps first, in the order they were pinned; then the ones running; then the rest.
  const rank = (a) => (pins.includes(a.p) ? pins.indexOf(a.p) : a.r ? 1000 : 2000);
  const sorted = [...list].sort((a, b) => rank(a) - rank(b) || a.n.localeCompare(b.n));
  const strip = el('div', { class: 'tv-apps' });
  if (!sorted.length) strip.append(el('p', { class: 'tv-note' }, 'Loading the Mac\'s apps…'));
  for (const a of sorted) {
    const b = el('button', { class: 'tv-app', 'data-id': 'app:' + a.p, 'data-path': a.p, onclick: () => {
      if (blocked()) return;
      send({ t: 'open', path: a.p }); toast('Opening ' + a.n); hideBar();
    } }, el('span', { class: 'pin' }, pins.includes(a.p) ? '★' : ''), el('span', { class: 'ic' }), el('span', { class: 'n' }, a.n));
    b.onhold = () => {
      const i = prefs.tvPins.indexOf(a.p);
      if (i >= 0) prefs.tvPins.splice(i, 1); else prefs.tvPins.push(a.p);
      savePrefs();
      toast(i >= 0 ? `Unpinned ${a.n}` : `Pinned ${a.n}`);
      renderBar();
      bar?.querySelector(`[data-id="${CSS.escape('app:' + a.p)}"]`)?.focus();
    };
    strip.append(b);
  }
  requestAnimationFrame(fillIcons);
  return strip;
}

/// Shows the icons it has, and asks the Mac for the ones on screen or just past it.
function fillIcons() {
  const strip = bar?.querySelector('.tv-apps');
  if (!strip) return;
  const { icons } = appsData();
  const edge = strip.getBoundingClientRect();
  const want = [];
  for (const b of strip.querySelectorAll('.tv-app')) {
    const p = b.dataset.path, ic = b.querySelector('.ic');
    if (icons.has(p)) { if (!ic.firstChild) ic.append(el('img', { src: 'data:image/png;base64,' + icons.get(p), alt: '' })); continue; }
    const r = b.getBoundingClientRect();
    if (!b.dataset.asked && r.right > edge.left - edge.width / 2 && r.left < edge.right + edge.width / 2) { b.dataset.asked = '1'; want.push(p); }
  }
  if (want.length) send({ t: 'icons', paths: want.slice(0, 40) });
}

// ---- Small menus above a button ----

function openPop(kind, anchor) {
  if (pop?.kind === kind) { closePop(); return; }
  closePop(false);
  const box = el('div', { class: 'tv-pop', role: 'menu' });
  const item = (ic, label, act, { cur = false, sub = '', id = label } = {}) => {
    const b = el('button', { class: 'tv-item' + (cur ? ' cur' : ''), 'data-id': 'pop:' + id, onclick: () => { act(); poke(); } });
    b.innerHTML = (cur ? icon('check') : ic ? icon(ic) : '<span class="sp"></span>') + `<span>${label}</span>` + (sub ? `<small>${sub}</small>` : '');
    return b;
  };
  const head = (t) => el('div', { class: 'tv-head' }, t);
  if (kind === 'screen') {
    const onExtra = !!app.displays.find((d) => d.id === app.displayId)?.virtual;
    box.append(head('Show on the TV'));
    for (const d of app.displays.filter((x) => !x.virtual)) {
      box.append(item(/built-in/i.test(d.name) ? 'mac' : 'display', d.name, () => chooseDisplay(d), { cur: d.id === app.displayId, id: 'd' + d.id }));
    }
    box.append(item('display', 'Extra display for this TV', chooseExtra, { cur: onExtra }),
      el('div', { class: 'tv-foot' }, 'The TV remembers this next time'));
  } else if (kind === 'picture') {
    box.append(head('Picture'));
    for (const [m, ic, label, sub] of [['fit', 'fit', 'Fit', 'black bars, nothing cut off'], ['zoom', 'fill', 'Zoom to fill', 'cuts a little off top and bottom'], ['stretch', 'stretch', 'Stretch to fill', 'fills the TV, a bit wider']]) {
      box.append(item(ic, label, () => { prefs.tvPicture = m; savePrefs(); view.setPicture(m); closePop(); renderBar(); }, { cur: prefs.tvPicture === m, sub }));
    }
    // How sharp the Mac sends its screen: the same setting as the phone's Settings › Picture quality.
    box.append(head('Quality'));
    for (const [q, label, sub] of [['auto', 'Auto', 'follows the network'], ['low', 'Low', 'less data, for slow Wi-Fi'], ['normal', 'Normal', 'steady, for most Wi-Fi'], ['high', 'Sharp', 'needs good Wi-Fi']]) {
      box.append(item('', label, () => {
        prefs.quality = q; savePrefs(); send({ t: 'quality', q }); closePop();
        toast(`Quality: ${label}`);
      }, { cur: prefs.quality === q, sub, id: 'q:' + q }));
    }
  } else if (kind === 'sleep') {
    box.append(head('Put the Mac to sleep in'));
    for (const [min, label] of [[15, '15 minutes'], [30, '30 minutes'], [45, '45 minutes'], [60, '1 hour'], [90, '90 minutes']]) {
      box.append(item('', label, () => { send({ t: 'sleeptimer', min }); closePop(); }));
    }
    if (sleepAt) box.append(item('close', 'Turn off the timer', () => { send({ t: 'sleeptimer', min: 0 }); closePop(); }));
  }
  root.append(box);
  pop = { box, kind };
  anchor.classList.add('open');
  // Above its button, kept on screen.
  const k = innerWidth / 960, a = anchor.getBoundingClientRect(), w = box.offsetWidth;
  box.style.left = Math.min(960 - w - 12, Math.max(12, (a.left + a.width / 2) / k - w / 2)) + 'px';
  box.style.bottom = (innerHeight - a.top) / k + 10 + 'px';
  (box.querySelector('.tv-item.cur') || box.querySelector('.tv-item'))?.focus();
  poke();
}

function closePop(refocus = true) {
  if (!pop) return;
  const kind = pop.kind;
  pop.box.remove(); pop = null;
  const b = bar?.querySelector(`[data-id="${kind}"]`);
  b?.classList.remove('open');
  if (refocus) b?.focus();
}

// ---- Screens ----

function chooseDisplay(d) {
  closePop();
  prefs.tvExtra = false;
  prefs.display = d.id;
  savePrefs();
  // Going back to a real screen takes the extra one away, so no windows are left on a screen nobody sees.
  const extra = app.displays.some((x) => x.virtual);
  if (extra) send({ t: 'vdisp', on: false });
  if (d.id !== app.displayId || extra) send({ t: 'display', id: d.id });
}

function chooseExtra() {
  closePop();
  prefs.tvExtra = true;
  savePrefs();
  if (app.displays.find((d) => d.id === app.displayId)?.virtual) return;
  addExtra();
}

/// A display shaped like this TV, which the Mac extends onto instead of showing a copy of a screen it has.
function addExtra() {
  extraTried = true;
  const w = 1920, h = Math.round(1920 * (innerHeight / Math.max(innerWidth, 1)));
  send({ t: 'vdisp', on: true, w, h });
  toast('Adding an extra display for this TV…');
}

/// The TV was last an extra display: make it one again. (The Mac takes the extra display away when the TV goes.)
function restoreExtra(displays) {
  if (!tvOn() || !prefs.tvExtra || prefs.remote || extraTried) return;
  if (displays.some((d) => d.virtual)) return;
  addExtra();
}

// ---- Remote mode ----
// The Mac stops sending its screen and sound, so protected video (Netflix, the Apple TV app) plays normally on it.

function setRemote(on) {
  prefs.remote = on;
  savePrefs();
  // Back from remote with an extra display: ask for it first, so the Mac goes straight to it.
  if (!on && tvOn() && prefs.tvExtra && !app.displays.some((d) => d.virtual)) { extraTried = false; restoreExtra(app.displays); }
  send({ t: 'remote', on });
  // With nothing on the TV, an extra display is a screen nobody can see: put it away until the screen is back.
  if (on && app.displays.some((d) => d.virtual)) send({ t: 'vdisp', on: false });
  if (on) view.resetVideo();
  emit('remote');
  // Back from remote: the old picture is wiped first, so the last frame from before (or the wrong display) never
  // flashes up.
  if (!on) { view.clearPicture(); hideBar(); }
  apply();
  if (on) bar?.querySelector('[data-id="show"]')?.focus();
}

function renderCard() {
  if (!(tvOn() && prefs.remote)) { card?.remove(); card = null; return; }
  if (card) return;
  card = el('div', { class: 'tv-card' }, el('div', { class: 'ic' }), el('h1', {}, 'Remote'),
    el('p', {}, 'The Mac\'s screen isn\'t shown here, so Netflix and other protected video play normally on the Mac. Play, skip and volume still work.'));
  card.firstChild.innerHTML = icon('remote');
  root.prepend(card);
}

// ---- Sleep timer ----

const minsLeft = () => Math.max(1, Math.ceil((sleepAt - Date.now()) / 60000));

function renderSleep() {
  if (sleepAt && Date.now() > sleepAt) sleepAt = 0;
  if (!tvOn() || !sleepAt) { badge?.remove(); badge = null; return; }
  if (!badge) { badge = el('div', { class: 'tv-badge' }); root.append(badge); }
  badge.innerHTML = icon('timer') + `<span>Sleep in ${minsLeft()} min</span>`;
  const p = bar?.querySelector('[data-id="sleep"] span');
  if (p) p.textContent = `Sleep · ${minsLeft()} min`;
}

// ---- Pointer mode ----
// The arrows move the Mac's pointer, faster the longer they're held. OK clicks, holding OK right-clicks, Back ends it.

function startPointer() {
  if (blocked()) return;
  // Pointer mode takes over the bar's history entry, so Back ends it.
  pointer = true;
  hideBar();
  hint?.remove();
  hint = el('div', { class: 'tv-phint' });
  hint.innerHTML = '<b>Pointer</b><span><i>◀ ▲ ▼ ▶</i>move (hold to speed up)</span><span><i>OK</i>click</span><span><i>Hold OK</i>right-click</span><span><i>Back</i>done</span>';
  root.append(hint);
  const h = hint;
  setTimeout(() => { if (pointer && hint === h) { h.classList.add('small'); h.innerHTML = '<b>Pointer</b><span><i>Back</i>done</span>'; } }, 6000);
  syncHistory();
}

function stopPointer(sync = true) {
  if (!pointer) return;
  pointer = false;
  held.clear(); okAt = 0;
  cancelAnimationFrame(loop); loop = 0;
  hint?.remove(); hint = null;
  if (sync) syncHistory();
}

function pointerKey(e, down) {
  if (ARROWS[e.key]) {
    stop(e);
    if (down) {
      if (e.repeat) return;
      if (!held.size) { moveStart = performance.now(); lastFrame = moveStart; }
      held.add(e.key);
      if (!loop) loop = requestAnimationFrame(step);
    } else held.delete(e.key);
    return;
  }
  if (isOK(e)) {
    stop(e);
    if (down) {
      if (!e.repeat) { okAt = performance.now(); okHeld = false; }
      else if (okAt && !okHeld && performance.now() - okAt > HOLD_MS) { okHeld = true; if (!blocked()) send({ t: 'click', b: 1, n: 1 }); }
    } else {
      if (okAt && !okHeld && !blocked()) send({ t: 'click', b: 0, n: 1 });
      okAt = 0;
    }
  }
}

function step(now) {
  loop = 0;
  if (!pointer || !held.size) return;
  const d = view.currentDisplay();
  // A frame's time can be a moment before the key was pressed.
  const dt = Math.min(Math.max(now - lastFrame, 0), 50) / 1000;
  lastFrame = now;
  const x = (held.has('ArrowRight') ? 1 : 0) - (held.has('ArrowLeft') ? 1 : 0);
  const y = (held.has('ArrowDown') ? 1 : 0) - (held.has('ArrowUp') ? 1 : 0);
  // About an eighth of the screen's width a second at first, rising to two thirds after a second and a half.
  const t = (now - moveStart) / 1000;
  const v = (d ? d.w : 1440) * (0.12 + 0.37 * Math.min(t, 1.5));
  const dx = x * v * dt, dy = y * v * dt;
  if ((dx || dy) && !blocked()) {
    const s = view.nextSeq();
    send({ t: 'mv', dx, dy, s });
    view.predictMove(s, dx, dy);
  }
  loop = requestAnimationFrame(step);
}
