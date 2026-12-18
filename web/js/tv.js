// TV mode: the page shows only the Mac's screen, for a TV (or a spare tablet) used as a monitor.
// Nothing is touched on screen. OK on the remote opens a panel of big buttons moved between with the arrow keys;
// the remote's own play/pause and skip buttons go straight to the Mac where the TV passes them to the browser.
import { app, prefs, savePrefs, send, toast, $, el, icon } from './core.js';
import * as view from './view.js';
import { toggleSound } from './sheets.js';

// Android TV, Google TV, Fire TV, and TVs' own browsers name themselves; an Android device with no touchscreen is a box.
const looksLikeTV = () => /Android ?TV|GoogleTV|BRAVIA|SmartTV|SMART-TV|AFT[A-Z]|Tizen|Web0S|CrKey|HbbTV|; ?TV;/i.test(navigator.userAgent)
  || (/Android/.test(navigator.userAgent) && navigator.maxTouchPoints === 0);

export const tvOn = () => prefs.tv === true;

let panel = null;
let hint = null;
let warned = false;

export function initTV() {
  if (prefs.tv == null) { prefs.tv = looksLikeTV(); savePrefs(); }
  if (tvOn() && prefs.remote) { prefs.remote = false; savePrefs(); }
  addEventListener('keydown', onKey, true);
  // On a touchscreen in TV mode (a spare tablet), touching the picture opens the controls instead of clicking the Mac.
  for (const t of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel', 'wheel']) {
    addEventListener(t, (e) => {
      if (!tvOn() || panel || !e.target.closest?.('#stage')) return;
      e.stopPropagation(); e.preventDefault();
      if (t === 'pointerdown' && app.live) openPanel();
    }, { capture: true, passive: false });
  }
  addEventListener('popstate', () => { if (panel && !history.state?.reachTV) closePanel(false); });
  if ('mediaSession' in navigator) {
    const set = (a, fn) => { try { navigator.mediaSession.setActionHandler(a, () => { if (tvOn()) fn(); }); } catch {} };
    set('play', () => media('play')); set('pause', () => media('play'));
    set('nexttrack', () => media('next')); set('previoustrack', () => media('prev'));
    set('seekforward', () => key(124)); set('seekbackward', () => key(123));
  }
  apply();
}

export function setTV(on) {
  prefs.tv = on;
  if (on) prefs.remote = false;
  savePrefs();
  apply();
  // The Mac sends the screen again if Remote had stopped it.
  if (on) send({ t: 'remote', on: false });
}

function apply() {
  const on = tvOn();
  $('#app').classList.toggle('tv', on);
  if (!on) closePanel();
  if (on) showHint();
  view.layout();
}

// A note at the start, so a first-time viewer knows what OK does. It fades after a few seconds.
function showHint() {
  hint?.remove();
  hint = el('div', { class: 'tv-hint' }, 'Press OK on the remote for controls');
  $('#app').append(hint);
  setTimeout(() => hint?.classList.add('gone'), 5000);
}

// ---- Sending ----

function blocked() {
  if (app.control) return false;
  if (!warned) { toast('Control is turned off on the Mac, so the remote can\'t play or pause. Turn on "Let phones control this Mac" in Reach\'s menu.', { ms: 6000 }); warned = true; }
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

function onKey(e) {
  if (!tvOn()) return;
  const name = MEDIA_KEYS[e.key] ? e.key : MEDIA_CODES[e.keyCode];
  if (name) { e.preventDefault(); e.stopPropagation(); if (!e.repeat || name.includes('Fast') || name.includes('Rewind')) MEDIA_KEYS[name](); return; }

  // A panel or the pairing card is up: the arrows move between its buttons.
  const box = panel || (!$('#overlay').classList.contains('hidden') ? $('#overlay') : null);
  if (box) {
    if (ARROWS[e.key]) { e.preventDefault(); e.stopPropagation(); moveFocus(box, e.key); return; }
    if (panel && (e.key === 'Escape' || e.key === 'GoBack' || e.key === 'BrowserBack')) { e.preventDefault(); closePanel(); }
    return; // Enter on a focused button clicks it, as usual.
  }
  if (!app.live) return;
  if (e.key === 'Enter' || e.key === ' ' || e.key === 'ContextMenu' || e.keyCode === 23) { e.preventDefault(); openPanel(); return; }
  // With no panel, the arrows are the Mac's: in most video players ← → skip and ↑ ↓ change the volume.
  if (ARROWS[e.key]) { e.preventDefault(); e.stopPropagation(); key(ARROWS[e.key]); }
}

// Moves focus to the nearest button in the arrow's direction.
function moveFocus(box, dir) {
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
  best?.focus();
}

// ---- The panel ----

function openPanel() {
  if (panel) return;
  hint?.remove(); hint = null;
  // Full screen needs a button press, and this is the first one the page is sure to get.
  const root = document.documentElement;
  if (!document.fullscreenElement) { try { root.requestFullscreen?.({ navigationUI: 'hide' })?.catch?.(() => {}); } catch {} }
  history.pushState({ reachTV: 1 }, '');
  panel = el('div', { class: 'tv-panel', role: 'dialog', 'aria-label': 'Controls' });
  render();
  $('#app').append(panel);
  panel.querySelector('.tv-btn')?.focus();
}

function closePanel(goBack = true) {
  if (!panel) return;
  panel.remove(); panel = null;
  if (goBack && history.state?.reachTV) history.back();
}

/// Called when the Mac's state changes (another display, sound), so an open panel shows it.
export function tvWelcome() { if (panel) render(); }

function render() {
  const keepFocus = document.activeElement?.dataset?.id;
  const btn = (id, ic, label, act, { wide = false, on = false } = {}) => {
    const b = el('button', { class: 'tv-btn' + (wide ? ' wide' : '') + (on ? ' on' : ''), 'data-id': id, onclick: act });
    b.innerHTML = icon(ic) + `<span>${label}</span>`;
    return b;
  };
  const row = (...kids) => el('div', { class: 'tv-row' }, ...kids);
  const displays = app.displays.map((d) =>
    btn('d' + d.id, /built-in/i.test(d.name) ? 'mac' : 'display', d.name, () => { send({ t: 'display', id: d.id }); prefs.display = d.id; savePrefs(); closePanel(); },
      { on: d.id === app.displayId }));
  const hasVirtual = app.displays.some((d) => d.virtual);
  panel.replaceChildren(
    el('h2', {}, app.mac || 'Reach'),
    row(btn('back', 'back', 'Back', () => key(123)), btn('play', 'playPause', 'Play / pause', () => media('play'), { wide: true }), btn('fwd', 'fwd', 'Forward', () => key(124))),
    row(btn('prev', 'prev', 'Previous', () => media('prev')), btn('next', 'next', 'Next', () => media('next')),
      btn('voldown', 'volDown', 'Volume −', () => media('voldown')), btn('volup', 'volUp', 'Volume +', () => media('volup')), btn('mute', 'mute', 'Mute', () => media('mute'))),
    row(btn('space', 'play', 'Space', () => key(49)), btn('esc', 'close', 'Esc', () => key(53)), btn('full', 'full', 'Full screen', () => key(3, ['ctrl', 'cmd']))),
    el('div', { class: 'tv-section' }, 'Show'),
    row(...displays,
      btn('vdisp', 'display', hasVirtual ? 'Remove extra display' : 'Add extra display', () => {
        // A 1080p-shaped display the Mac can extend onto, instead of a copy of one it has.
        const st = $('#stage');
        const w = 1920, h = Math.round(1920 * (st.clientHeight / Math.max(st.clientWidth, 1)));
        send({ t: 'vdisp', on: !hasVirtual, w, h });
        toast(hasVirtual ? 'Removing the extra display…' : 'Adding an extra display for this TV…');
        closePanel();
      })),
    el('div', { class: 'tv-section' }, 'This TV'),
    row(
      btn('sound', prefs.sound ? 'soundOn' : 'soundOff', prefs.sound ? 'Mac sound here: on' : 'Mac sound here: off', async () => { await toggleSound(); render(); }, { on: prefs.sound }),
      btn('leave', 'phone', 'Leave TV mode', () => { setTV(false); toast('TV mode off. Turn it back on in More › Settings.'); }),
      btn('close', 'close', 'Close', () => closePanel())),
  );
  (keepFocus && panel.querySelector(`[data-id="${keepFocus}"]`))?.focus();
}
