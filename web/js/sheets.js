// Bottom sheets: Apps, Commands, More (power, windows, displays, clipboard, files, settings), history, toolbar.
import { app, prefs, savePrefs, send, haptic, toast, $, el, icon, token, emit, on } from './core.js';
import { ITEMS, renderToolbar, resendHistory, sendCombo, prettyCombo, swipe3 } from './controls.js';
import { startAudio } from './audio.js';
import { setTV } from './tv.js';

const sheet = $('#sheet'), scrim = $('#sheetScrim'), body = $('#sheetBody');
let current = '';

// The phone's back button or gesture closes the sheet instead of leaving the page. Each sheet adds a step to the
// browser's history; a sheet opened from another (More, then Settings) goes back to the one it came from.
let depth = 0;      // history steps the open sheets added
let under = [];     // sheets beneath the one showing

export function openSheet(name) {
  if (current !== name) {
    if (current) under.push(current);
    history.pushState({ reachSheet: ++depth }, '');
  }
  show(name);
}

function show(name) {
  current = name;
  closing++;
  body.replaceChildren();
  sheet.style.transition = sheet.style.transform = sheet.style.animation = scrim.style.transition = scrim.style.opacity = '';
  sheet.classList.remove('hidden');
  scrim.classList.remove('hidden');
  ({ apps: showApps, commands: showCommands, more: showMore, history: showHistory, toolbar: showToolbarEditor,
    settings: showSettings, clipboard: showClipboard, shortcuts: showShortcuts, shot: showShot, install: showInstall })[name]?.();
}

/// Takes back the history steps the sheets added, so the next back press leaves Reach as usual.
function unwind() {
  current = ''; under = [];
  if (depth) { const n = depth; depth = 0; history.go(-n); }
}

addEventListener('popstate', (e) => {
  const d = e.state?.reachSheet || 0;
  if (d > depth) { history.go(depth - d); return; }  // forward into a sheet that's already closed
  if (d === depth) return;
  depth = d;
  if (d === 0) { haptic(); dismissSheet(); return; }
  const name = under[d - 1];
  under.length = d - 1;
  show(name);
});

let closing = 0;

export function closeSheet() {
  unwind();
  closing++;
  sheet.classList.add('hidden');
  scrim.classList.add('hidden');
  sheet.style.transition = sheet.style.transform = scrim.style.transition = scrim.style.opacity = '';
  body.replaceChildren();
}

// Which way the sheet leaves: down for the bottom sheet, sideways when it sits beside the screen.
const sideways = matchMedia('(orientation: landscape) and (max-height: 520px)');
const exitDir = () => (!sideways.matches ? { axis: 'Y', sign: 1 } : { axis: 'X', sign: $('#app').classList.contains('controls-left') ? -1 : 1 });
const place = (d, px) => { sheet.style.transform = `translate${d.axis}(${px}px)`; };

/// Slides the sheet out and then closes it.
function dismissSheet() {
  if (sheet.classList.contains('hidden')) return;
  unwind();
  const d = exitDir();
  const size = d.axis === 'Y' ? sheet.offsetHeight : sheet.offsetWidth;
  const id = ++closing;
  sheet.style.transition = 'transform .22s cubic-bezier(.3, .7, .4, 1)';
  scrim.style.transition = 'opacity .22s';
  place(d, d.sign * (size + 20));
  scrim.style.opacity = '0';
  setTimeout(() => { if (id === closing) closeSheet(); }, 230);
}

/// Drag the sheet by its header: it follows the finger, and closes if pulled far or flicked.
function dragToClose(handle) {
  let start = null;
  handle.addEventListener('pointerdown', (e) => {
    if (e.target.closest('button')) return;
    const d = exitDir();
    start = { d, p: d.axis === 'Y' ? e.clientY : e.clientX, t: performance.now(), last: 0, lastT: performance.now(), v: 0,
      size: d.axis === 'Y' ? sheet.offsetHeight : sheet.offsetWidth };
    try { handle.setPointerCapture(e.pointerId); } catch {}
    sheet.style.animation = 'none';
    sheet.style.transition = scrim.style.transition = 'none';
  });
  handle.addEventListener('pointermove', (e) => {
    if (!start) return;
    const { d } = start;
    let off = ((d.axis === 'Y' ? e.clientY : e.clientX) - start.p) * d.sign;
    if (off < 0) off = -Math.sqrt(-off) * 2;            // a little give the wrong way
    const now = performance.now();
    start.v = (off - start.last) / Math.max(1, now - start.lastT);
    start.last = off; start.lastT = now;
    place(d, off * d.sign);
    scrim.style.opacity = String(Math.max(0, 1 - Math.max(0, off) / start.size));
  });
  const end = () => {
    if (!start) return;
    const { last, v, size, d } = start;
    start = null;
    if (last > size * 0.3 || (v > 0.45 && last > 12)) { haptic(); dismissSheet(); return; }
    sheet.style.transition = 'transform .25s cubic-bezier(.2, .9, .3, 1.15)';
    scrim.style.transition = 'opacity .25s';
    place(d, 0); scrim.style.opacity = '';
  };
  handle.addEventListener('pointerup', end);
  handle.addEventListener('pointercancel', end);
}

function title(t) { $('#sheetTitle').textContent = t; }

export function initSheets() {
  $('#sheetClose').innerHTML = icon('close');
  $('#sheetClose').addEventListener('click', dismissSheet);
  scrim.addEventListener('click', dismissSheet);
  document.querySelectorAll('#tabs [data-sheet]').forEach((t) => t.addEventListener('click', () => { haptic(); openSheet(t.dataset.sheet); }));
  $('#btnHistory').addEventListener('click', () => openSheet('history'));
  dragToClose($('.sheet-head'));
  on('sheet', (name) => { haptic(); openSheet(name); });
}

// ---- Apps ----

let appList = [];
const iconCache = new Map();
let iconObserver;

function showApps() {
  title('Apps');
  const search = el('input', { class: 'search', type: 'search', placeholder: 'Search apps', autocomplete: 'off' });
  const grid = el('div', { class: 'grid' });
  body.append(search, grid);
  const render = () => {
    const q = search.value.trim().toLowerCase();
    grid.replaceChildren();
    const list = appList.filter((a) => !q || a.n.toLowerCase().includes(q));
    // Running apps first.
    list.sort((a, b) => (b.r - a.r) || a.n.localeCompare(b.n));
    for (const a of list) {
      const img = iconCache.has(a.p) ? el('img', { src: 'data:image/png;base64,' + iconCache.get(a.p), alt: '' }) : el('div', { class: 'ph' });
      const b = el('button', { class: 'app' + (a.r ? ' running' : ''), onclick: () => { send({ t: 'open', path: a.p }); haptic(); closeSheet(); toast('Opening ' + a.n); } }, img, el('span', {}, a.n));
      b.dataset.path = a.p;
      grid.append(b);
      if (!iconCache.has(a.p)) iconObserver.observe(b);
    }
    if (!list.length) grid.append(el('p', { class: 'note' }, appList.length ? 'No apps match.' : 'Loading…'));
  };
  const want = new Set();
  let timer;
  iconObserver = new IntersectionObserver((entries) => {
    for (const e of entries) if (e.isIntersecting) { want.add(e.target.dataset.path); iconObserver.unobserve(e.target); }
    clearTimeout(timer);
    timer = setTimeout(() => { if (want.size) { send({ t: 'icons', paths: [...want].slice(0, 40) }); want.clear(); } }, 60);
  }, { root: body });
  search.addEventListener('input', render);
  showApps.render = render;
  render();
  send({ t: 'apps' });
}

/// The Mac's apps and the icons fetched so far, for TV mode's apps row.
export const appsData = () => ({ list: appList, icons: iconCache });

export function onApps(msg) {
  appList = msg.list || [];
  emit('apps');
  if (current === 'apps') showApps.render?.();
}

export function onIcons(msg) {
  for (const [p, b64] of Object.entries(msg.map || {})) iconCache.set(p, b64);
  emit('icons');
  if (current !== 'apps') return;
  body.querySelectorAll('.app').forEach((b) => {
    const p = b.dataset.path;
    const ph = b.querySelector('.ph');
    if (ph && iconCache.has(p)) ph.replaceWith(el('img', { src: 'data:image/png;base64,' + iconCache.get(p), alt: '' }));
  });
}

// ---- Commands (menus of the app in front) ----

let menuData = null;

function showCommands() {
  title('Commands');
  const search = el('input', { class: 'search', type: 'search', placeholder: 'Find a command', autocomplete: 'off' });
  const head = el('p', { class: 'note' }, 'Reading menus…');
  const list = el('div', { class: 'list' });
  body.append(search, head, list);
  const render = () => {
    list.replaceChildren();
    if (!menuData) return;
    head.textContent = menuData.err === 'access'
      ? 'Reach needs Accessibility permission on the Mac to read menus.'
      : `${menuData.app} · ${menuData.items.length} commands`;
    const q = search.value.trim().toLowerCase();
    const words = q.split(/\s+/).filter(Boolean);
    let shown = 0;
    for (const it of menuData.items) {
      const text = it.p.join(' ').toLowerCase();
      if (words.length && !words.every((w) => text.includes(w))) continue;
      const name = it.p[it.p.length - 1];
      const where = it.p.slice(0, -1).join(' › ');
      const row = el('button', { class: 'row' + (it.e ? '' : ' disabled'), onclick: () => {
        if (!it.e) return;
        send({ t: 'menurun', path: it.p }); haptic(); closeSheet();
      } }, el('div', { class: 't' }, name, el('small', {}, where)), el('span', { class: 'kbd' }, it.k || ''));
      list.append(row);
      if (++shown > 250) break;
    }
  };
  search.addEventListener('input', render);
  showCommands.render = render;
  menuData = null;
  send({ t: 'menus' });
  setTimeout(() => search.focus(), 250);
}

export function onMenus(msg) {
  menuData = msg;
  if (current === 'commands') showCommands.render?.();
}

// ---- More ----

function tile(ic, label, fn, on = false) {
  // A short flash shows the tap went through, since most tiles leave the sheet open.
  const t = el('button', { class: 'tile' + (on ? ' on' : ''), onclick: () => {
    haptic(); fn(t);
    t.classList.remove('flash'); void t.offsetWidth; t.classList.add('flash');
  } });
  t.innerHTML = icon(ic);
  t.append(el('span', {}, label));
  return t;
}

function showMore() {
  title(app.mac || 'More');
  body.append(el('div', { class: 'section' }, 'Mac'),
    el('div', { class: 'tiles' },
      tile('lock', 'Lock', () => { send({ t: 'sys', a: 'lock' }); }),
      tile('unlock', 'Unlock', () => { send({ t: 'sys', a: 'unlock' }); }),
      tile('sleep', 'Sleep', () => confirmThen('Put the Mac to sleep? You can\'t wake it from the phone.', () => send({ t: 'sys', a: 'sleep' }))),
      tile('screenOff', 'Screen off', () => { send({ t: 'sys', a: 'displaysleep' }); }),
      tile('sun', 'Wake screen', () => { send({ t: 'sys', a: 'wake' }); }),
      tile('forceQuit', 'Force Quit', () => { send({ t: 'sys', a: 'forcequit' }); }),
    ));

  body.append(el('div', { class: 'section' }, 'Windows'),
    el('div', { class: 'tiles' },
      tile('winLeft', 'Left half', () => win('left')), tile('winRight', 'Right half', () => win('right')),
      tile('winMax', 'Fill screen', () => win('max')), tile('winCenter', 'Center', () => win('center')),
      tile('winNext', 'Next display', () => win('next')), tile('winCenter', 'Bring here', () => win('here')),
    ),
    el('div', { class: 'tiles', style: { marginTop: '8px' } },
      tile('mission', 'Mission Control', () => sys('mission')), tile('apps', 'App windows', () => sys('appwindows')),
      tile('desktop', 'Desktop', () => sys('desktop')), tile('spaceL', 'Desktop left', () => sys('spaceleft')),
      tile('spaceR', 'Desktop right', () => sys('spaceright')), tile('launch', 'Launchpad', () => sys('launchpad')),
      tile('search', 'Spotlight', () => sys('spotlight')), tile('shot', 'Screenshot', takeShot),
    ));

  // Displays
  body.append(el('div', { class: 'section' }, 'Screen'));
  const displays = el('div', { class: 'list' });
  for (const d of app.displays) {
    const row = el('button', { class: 'row', onclick: () => { send({ t: 'display', id: d.id }); prefs.display = d.id; savePrefs(); haptic(); closeSheet(); } },
      el('span', { html: icon(d.virtual ? 'phone' : 'display') }),
      el('div', { class: 't' }, d.name, el('small', {}, `${Math.round(d.w)} × ${Math.round(d.h)}${d.main ? ' · main' : ''}`)),
      d.id === app.displayId ? el('span', { html: icon('check'), style: { color: 'var(--accent)' } }) : '');
    row.querySelector('svg').style.cssText = 'width:22px;height:22px';
    displays.append(row);
  }
  body.append(displays);
  const hasVirtual = app.displays.some((d) => d.virtual);
  const vrow = el('div', { class: 'setting' },
    el('div', { class: 't' }, 'Phone-shaped display', el('small', {}, 'Adds a display to the Mac that fits this phone. Drag windows onto it.')),
    switchInput(hasVirtual, (on) => {
      const st = $('#stage');
      const k = prefs.vdispScale || 1.5;
      send({ t: 'vdisp', on, w: Math.round(st.clientWidth * k), h: Math.round(st.clientHeight * k) });
      closeSheet();
      toast(on ? 'Adding the phone display…' : 'Removing the phone display…');
    }));
  body.append(vrow);
  body.append(el('div', { class: 'setting' }, el('div', { class: 't' }, 'Phone display size'),
    seg([['1.25', 'Larger'], ['1.5', 'Medium'], ['2', 'More space']], String(prefs.vdispScale), (v) => { prefs.vdispScale = parseFloat(v); savePrefs(); })));
  body.append(el('div', { class: 'setting' }, el('div', { class: 't' }, 'Picture quality', el('small', {}, 'Auto follows the network: softer on slow Wi-Fi instead of stuttering, sharper on good Wi-Fi. Normal stays the same')),
    seg([['auto', 'Auto'], ['low', 'Low'], ['normal', 'Normal'], ['high', 'Sharp']], prefs.quality, (v) => { prefs.quality = v; savePrefs(); send({ t: 'quality', q: v }); })));

  body.append(el('div', { class: 'section' }, 'Share'),
    el('div', { class: 'tiles' },
      tile('clip', 'Clipboard', () => openSheet('clipboard')),
      tile('file', 'Send files', () => $('#filePick').click()),
      tile('gear', 'Settings', () => openSheet('settings')),
      installed() ? '' : tile('install', 'Install app', () => installApp()),
    ));
}

// ---- Install as an app ----
// Opened from its home-screen icon, Reach runs on its own, without the browser's bars.
// Android browsers offer an install prompt Reach can show; iPhone has no prompt, so the sheet shows the steps.

let installPrompt = null;
addEventListener('beforeinstallprompt', (e) => {
  e.preventDefault();
  installPrompt = e;
  // Offer it once, a little after connecting, rather than every visit.
  if (!prefs.installOffered) setTimeout(() => {
    if (!installPrompt || installed() || prefs.installOffered) return;
    prefs.installOffered = true; savePrefs();
    toast('Open Reach straight from your home screen, without the browser.', { action: 'Install', onAction: installApp, ms: 9000 });
  }, 8000);
});
addEventListener('appinstalled', () => { installPrompt = null; toast('Reach is on your home screen. Open it from there next time.', { ms: 5000 }); });

export const installed = () => matchMedia('(display-mode: standalone), (display-mode: fullscreen)').matches || navigator.standalone === true;

export async function installApp() {
  if (installPrompt) {
    const p = installPrompt;
    installPrompt = null;
    try { await p.prompt(); } catch { openSheet('install'); }
    return;
  }
  openSheet('install');
}

function showInstall() {
  title('Install Reach');
  const ua = navigator.userAgent;
  const iphone = /iPhone|iPad|iPod/.test(ua) || (navigator.maxTouchPoints > 1 && /Macintosh/.test(ua));
  const steps = iphone
    ? ['Open this page in Safari (Brave and Chrome work too on iOS 16.4 and later).',
       'Tap the Share button (the square with an arrow).',
       'Tap Add to Home Screen, then Add.',
       'Open Reach from its new icon. If it asks for a pairing code, it\'s in Reach\'s menu on the Mac. It only asks once.']
    : ['Tap the browser\'s ⋮ menu.',
       'Tap Install app (some browsers call it Add to Home screen), then Install.',
       'Open Reach from its new icon.'];
  body.append(el('p', { class: 'note' }, 'Reach opens straight from its icon, full screen, with no address bar. Everything else works the same.'),
    el('ol', { class: 'steps' }, ...steps.map((t) => el('li', {}, t))));
  body.append(el('div', { class: 'section' }, 'Nothing showed up?'),
    el('ul', { class: 'steps' }, ...(iphone
      ? ['Swipe left past your last Home Screen page to the App Library: new icons land there when the Home Screen is full.',
         'Add to Home Screen is in the Share sheet. Scroll down past the apps row if you don\'t see it.']
      : ['Xiaomi, Redmi, POCO, Oppo, Vivo and some others block browsers from adding icons until you allow it: Settings › Apps › Brave (or Chrome) › Other permissions › Home screen shortcuts › Allow. Then install again.',
         'Look in the app drawer (swipe up on the home screen) as well as on the home screen.',
         'If the browser asks Install or Create shortcut, pick Install.',
         'Still nothing? Chrome does it most reliably on Android: open this same address in Chrome and install from there.']
    ).map((t) => el('li', {}, t))));
  // The icon keeps this address. A home Wi-Fi address can change and doesn't work away from home; Tailscale's does both.
  const h = location.hostname;
  const tailscale = /^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\./.test(h) || h.endsWith('.ts.net');
  body.append(el('p', { class: 'note' }, tailscale
    ? `The icon opens Reach at ${h}, your Tailscale address, so it works at home and away.`
    : `The icon opens Reach at ${h}. If you use Tailscale, add it from the Tailscale address instead, so it works away from home too and keeps working if your Wi-Fi gives the Mac a new address.`));
}

// These leave the sheet open, so several can be used in a row.
function sys(a) { send({ t: 'sys', a }); }
function win(a) { send({ t: 'win', a }); }

function confirmThen(msg, fn) {
  if (confirm(msg)) { fn(); closeSheet(); }
}

function switchInput(checked, onChange) {
  const i = el('input', { type: 'checkbox', class: 'switch' });
  i.checked = !!checked;
  i.addEventListener('change', () => { haptic(); onChange(i.checked); });
  return i;
}

function seg(options, value, onChange) {
  const box = el('div', { class: 'seg' });
  for (const [v, label] of options) {
    const b = el('button', { class: v === value ? 'on' : '' }, label);
    b.addEventListener('click', () => { box.querySelectorAll('button').forEach((x) => x.classList.remove('on')); b.classList.add('on'); haptic(); onChange(v); });
    box.append(b);
  }
  return box;
}

// ---- Screenshot ----

let shot = null; // {url, blob, name, folder}

/// Reach on the Mac takes the picture itself and sends it here.
export function takeShot() {
  send({ t: 'shot' });
  toast('Taking a screenshot…', { ms: 1200 });
}

export function onShot(msg) {
  const bin = atob(msg.img), bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  if (shot) URL.revokeObjectURL(shot.url);
  const blob = new Blob([bytes], { type: 'image/png' });
  shot = { blob, url: URL.createObjectURL(blob), name: msg.name || 'Screenshot.png', folder: msg.folder || 'Desktop' };
  openSheet('shot');
}

function showShot() {
  title('Screenshot');
  if (!shot) { body.append(el('div', { class: 'clip-preview' }, 'No screenshot yet')); return; }
  const file = new File([shot.blob], shot.name, { type: 'image/png' });
  const canShare = !!navigator.canShare?.({ files: [file] });
  const save = () => {
    const a = el('a', { href: shot.url, download: shot.name });
    document.body.append(a); a.click(); a.remove();
  };
  const copy = async () => {
    try { await navigator.clipboard.write([new ClipboardItem({ 'image/png': shot.blob })]); toast('Copied to this phone'); }
    catch { toast('The phone wouldn\'t allow copying the image', { error: true }); }
  };
  const share = async () => { try { await navigator.share({ files: [file] }); } catch {} };
  const pill = (label, fn, primary) => el('button', { class: 'pill' + (primary ? ' primary' : ''), style: { flex: 1 }, onclick: () => { haptic(); fn(); } }, label);
  const row = (...kids) => el('div', { class: 'shot-row' }, ...kids);
  body.append(
    el('img', { class: 'shot-preview', src: shot.url, alt: 'Screenshot of the Mac' }),
    el('div', { class: 'section' }, 'On this phone'),
    row(pill('Save', save, true), canShare ? pill('Share', share) : null, pill('Copy', copy)),
    el('div', { class: 'section' }, 'On the Mac'),
    row(pill('Copy', () => send({ t: 'shotkeep', a: 'clip' })), pill('Save to ' + shot.folder, () => send({ t: 'shotkeep', a: 'file' }))),
    row(pill('Take another', takeShot)),
  );
}

// ---- Clipboard ----

let macClip = null; // {text} or {img}

export function onClip(msg) {
  if (msg.blocked) {
    toast('The Mac keeps its clipboard private. In Reach\'s menu on the Mac, click Allow next to Copy from this Mac.', { error: true, ms: 6000 });
    return;
  }
  macClip = msg.img ? { img: msg.img } : { text: msg.text || '' };
  if (current === 'clipboard') showClipboard();
  else if (!msg.asked && (msg.text || msg.img)) {
    toast(msg.img ? 'The Mac copied an image' : 'The Mac copied: ' + msg.text.slice(0, 40) + (msg.text.length > 40 ? '…' : ''),
      { action: 'Copy', onAction: () => copyMacClip() });
  }
}

async function copyMacClip() {
  try {
    if (macClip?.text != null) await navigator.clipboard.writeText(macClip.text);
    else if (macClip?.img) {
      const blob = await (await fetch('data:image/png;base64,' + macClip.img)).blob();
      await navigator.clipboard.write([new ClipboardItem({ 'image/png': blob })]);
    }
    toast('Copied to this phone');
  } catch (e) { toast('The phone wouldn\'t allow copying', { error: true }); }
}

function showClipboard() {
  title('Clipboard');
  body.replaceChildren();
  body.append(el('div', { class: 'section' }, 'From this phone'));
  const pasteToo = switchInput(true, () => {});
  body.append(
    el('div', { class: 'setting' }, el('div', { class: 't' }, 'Paste on the Mac too'), pasteToo),
    el('button', { class: 'pill primary', style: { width: '100%', marginTop: '8px' }, onclick: async () => {
      try {
        const items = navigator.clipboard.read ? await navigator.clipboard.read() : null;
        if (items) {
          for (const it of items) {
            const imgType = it.types.find((t) => t.startsWith('image/'));
            if (imgType) {
              const blob = await it.getType(imgType);
              const b64 = await blobToBase64(blob);
              send({ t: 'clip', img: b64 });
              if (pasteToo.checked) send({ t: 'char', c: 'v', mods: ['cmd'] });
              toast('Sent the image to the Mac'); return;
            }
          }
        }
        const text = await navigator.clipboard.readText();
        send({ t: 'clip', text, paste: pasteToo.checked });
        toast('Sent to the Mac clipboard');
      } catch (e) { toast('The phone wouldn\'t share its clipboard', { error: true }); }
    } }, 'Send phone clipboard to Mac'));

  body.append(el('div', { class: 'section' }, 'From the Mac'));
  const prev = el('div', { class: 'clip-preview' });
  if (macClip?.img) prev.append(el('img', { src: 'data:image/png;base64,' + macClip.img }));
  else prev.textContent = macClip?.text || 'Nothing yet';
  body.append(prev,
    el('div', { style: { display: 'flex', gap: '8px', marginTop: '8px' } },
      el('button', { class: 'pill', onclick: () => send({ t: 'clipget' }) }, 'Refresh'),
      el('button', { class: 'pill primary', style: { flex: 1 }, onclick: copyMacClip }, 'Copy to this phone')));
  if (!macClip) send({ t: 'clipget' });
}

function blobToBase64(blob) {
  return new Promise((res) => { const r = new FileReader(); r.onload = () => res(String(r.result).split(',')[1]); r.readAsDataURL(blob); });
}

// ---- Files ----

export function initFiles() {
  const pick = $('#filePick');
  pick.addEventListener('change', async () => {
    const files = [...pick.files];
    pick.value = '';
    closeSheet();
    for (const f of files) await upload(f, files.length === 1);
  });
}

function upload(file, paste) {
  return new Promise((resolve) => {
    const bar = el('div');
    const t = el('div', { class: 'toast' }, el('div', { style: { flex: 1 } }, el('div', {}, 'Sending ' + file.name), el('div', { class: 'progress' }, bar)));
    $('#toasts').append(t);
    const xhr = new XMLHttpRequest();
    xhr.open('POST', `/api/upload?name=${encodeURIComponent(file.name)}&paste=${paste ? 1 : 0}`);
    xhr.setRequestHeader('Authorization', 'Bearer ' + token.get());
    xhr.upload.onprogress = (e) => { if (e.lengthComputable) bar.style.width = (100 * e.loaded / e.total).toFixed(1) + '%'; };
    xhr.onload = () => {
      t.remove();
      if (xhr.status === 200) toast(`Sent ${file.name}`); else toast(`Couldn't send ${file.name}`, { error: true });
      resolve();
    };
    xhr.onerror = () => { t.remove(); toast(`Couldn't send ${file.name}`, { error: true }); resolve(); };
    xhr.send(file);
  });
}

// ---- History ----

function showHistory() {
  title('Sent text');
  if (!prefs.history.length) { body.append(el('p', { class: 'note' }, 'Text you send from the Type box shows up here.')); return; }
  const list = el('div', { class: 'list' });
  for (const h of prefs.history) {
    list.append(el('button', { class: 'row', onclick: () => { closeSheet(); resendHistory(h); haptic(); } },
      el('div', { class: 't' }, h.length > 140 ? h.slice(0, 140) + '…' : h)));
  }
  body.append(list, el('button', { class: 'pill danger', style: { width: '100%', marginTop: '12px' }, onclick: () => { prefs.history = []; savePrefs(); closeSheet(); } }, 'Clear history'));
}

// ---- Settings ----

function showSettings() {
  title('Settings');
  body.append(el('div', { class: 'section' }, 'Touching the screen'),
    seg([['direct', 'Tap where you touch'], ['pointer', 'Use as trackpad']], prefs.mode, (v) => { prefs.mode = v; savePrefs(); }),
    el('p', { class: 'note' }, prefs.mode === 'direct'
      ? 'Tap to click, drag to scroll, hold then drag to move things, two fingers to zoom or right-click. Three and four fingers work as on the Mac\'s trackpad.'
      : 'The screen moves the pointer like a trackpad. Pinch to zoom.'));

  const slider = (label, key, min, max, step) => {
    const i = el('input', { type: 'range', min, max, step, value: prefs[key] });
    i.addEventListener('input', () => { prefs[key] = parseFloat(i.value); savePrefs(); });
    return el('div', { class: 'setting' }, el('div', { class: 't' }, label), i);
  };
  const toggle = (label, key, hint, after) => el('div', { class: 'setting' }, el('div', { class: 't' }, label, hint ? el('small', {}, hint) : ''),
    switchInput(prefs[key], (v) => { prefs[key] = v; savePrefs(); after?.(v); }));

  body.append(el('div', { class: 'section' }, 'Trackpad'),
    slider('Pointer speed', 'speed', 0.4, 2.5, 0.05),
    slider('Scroll speed', 'scrollSpeed', 0.4, 2.5, 0.05),
    toggle('Natural scrolling', 'natural', 'Content follows your fingers', () => { prefs.naturalChosen = true; savePrefs(); }),
    toggle('Follow the pointer when zoomed', 'followPointer'),
    toggle('Haptics', 'haptics'),
    el('div', { class: 'setting' }, el('div', { class: 't' }, 'Three fingers left or right', el('small', {}, 'Four fingers switch desktops either way')),
      seg([['pages', 'Back and forward'], ['spaces', 'Switch desktops']], swipe3(), (v) => { prefs.swipe3 = v; savePrefs(); })),
    el('p', { class: 'note' }, 'Tap to click · two-finger tap to right-click · two fingers to scroll · hold to drag, or tap then touch again and drag. '
      + 'Three or four fingers do what they do on the Mac\'s trackpad: up for Mission Control' + (app.gestures?.expose ? ', down for the app\'s windows' : '')
      + (app.gestures?.launchpad === false ? '' : ', pinch four together for Apps') + (app.gestures?.desktop === false ? '' : ', spread four apart for the desktop') + '. Works on the screen too, in either mode.'));

  body.append(el('div', { class: 'section' }, 'Landscape'),
    el('div', { class: 'setting' }, el('div', { class: 't' }, 'Controls side', el('small', {}, 'The Mac\'s screen takes the other side')),
      seg([['left', 'Left'], ['right', 'Right']], prefs.controlsSide, (v) => { prefs.controlsSide = v; savePrefs(); emit('side'); })));

  body.append(el('div', { class: 'section' }, 'TV'),
    toggle('TV mode', 'tv', 'Only the Mac\'s screen, for a TV or spare tablet used as a monitor. Press OK on the TV remote for controls: play, volume, apps, the pointer, displays and a sleep timer.',
      (v) => { closeSheet(); setTV(v); }));

  body.append(el('div', { class: 'section' }, 'Toolbar'),
    el('button', { class: 'row', onclick: () => openSheet('toolbar') }, el('div', { class: 't' }, 'Choose toolbar keys', el('small', {}, prefs.toolbar.length + ' keys'))));

  body.append(el('button', { class: 'row', onclick: () => openSheet('shortcuts') },
    el('div', { class: 't' }, 'Your shortcuts', el('small', {}, prefs.shortcuts.length ? prefs.shortcuts.map((x) => prettyCombo(x.combo)).join('  ') : 'Make your own key combinations, for every app or for one app'))));

  // Apple Shortcuts / automation
  const tok = token.get();
  const base = location.origin;
  body.append(el('div', { class: 'section' }, 'Apple Shortcuts and automation'),
    el('p', { class: 'note' }, 'In the Shortcuts app, add "Get Contents of URL", set Method to POST, and add a header Authorization with the value below. Actions: lock, unlock, sleep, displaysleep, wake, status.'),
    el('div', { class: 'clip-preview mono' }, `${base}/api/action?a=lock`),
    el('div', { class: 'clip-preview mono', style: { marginTop: '6px' } }, 'Bearer ' + tok),
    el('button', { class: 'pill', style: { width: '100%', marginTop: '8px' }, onclick: async () => {
      try { await navigator.clipboard.writeText('Bearer ' + tok); toast('Copied'); } catch { toast('Couldn\'t copy', { error: true }); }
    } }, 'Copy header value'));

  body.append(el('div', { class: 'section' }, 'This Mac'),
    el('p', { class: 'note' }, `Connected to ${app.mac}. Keyboard layout on the Mac: ${app.layout || 'unknown'}.`),
    el('button', { class: 'pill danger', style: { width: '100%' }, onclick: () => {
      if (!confirm('Forget this Mac? You\'ll need a new pairing code to connect again.')) return;
      token.clear(); location.reload();
    } }, 'Forget this Mac'));
}

// ---- Toolbar editor ----

// ---- Your shortcuts: make key combinations for the toolbar ----

const SUGGESTED = [
  ['Select all', 'cmd+a'], ['Find', 'cmd+f'], ['Save', 'cmd+s'], ['Redo', 'cmd+shift+z'], ['New tab', 'cmd+t'],
  ['Close tab', 'cmd+w'], ['Reopen tab', 'cmd+shift+t'], ['Next tab', 'ctrl+tab'], ['Switch app', 'cmd+tab'],
  ['Spotlight', 'cmd+space'], ['Emoji', 'ctrl+cmd+space'], ['Comment', 'cmd+/'], ['Hide app', 'cmd+h'],
  ['Minimise', 'cmd+m'], ['Quit app', 'cmd+q'], ['Screenshot area', 'cmd+shift+4'], ['Force quit', 'cmd+opt+esc'],
  ['Refresh', 'cmd+r'], ['Settings', 'cmd+,'], ['Start of line', 'cmd+left'], ['End of line', 'cmd+right'],
  ['Delete word', 'opt+delete'], ['Lock screen', 'ctrl+cmd+q'],
];
const SPECIAL_KEYS = [['return', 'Return ↩'], ['tab', 'Tab ⇥'], ['space', 'Space'], ['delete', 'Delete ⌫'], ['fwddelete', 'Forward delete ⌦'],
  ['esc', 'Esc'], ['left', 'Left ←'], ['right', 'Right →'], ['up', 'Up ↑'], ['down', 'Down ↓'], ['home', 'Home'], ['end', 'End'],
  ['pgup', 'Page up'], ['pgdn', 'Page down'], ...Array.from({ length: 12 }, (_, i) => ['f' + (i + 1), 'F' + (i + 1)])];

function showShortcuts() {
  title('Your shortcuts');
  const mods = new Set();
  let key = '';
  const combo = () => (key ? [...['ctrl', 'opt', 'shift', 'cmd'].filter((m) => mods.has(m)), key].join('+') : '');

  const preview = el('div', { class: 'combo-preview' });
  const keyField = el('input', { class: 'field key-field', placeholder: 'Type a key', maxlength: '2', autocapitalize: 'off', autocorrect: 'off', autocomplete: 'off', spellcheck: 'false' });
  const special = el('select', { class: 'field key-select' }, el('option', { value: '' }, 'or a special key…'), ...SPECIAL_KEYS.map(([v, l]) => el('option', { value: v }, l)));
  const name = el('input', { class: 'field', placeholder: 'Name (optional), e.g. Find', style: { marginTop: '8px' } });
  // Where it shows: in every app, or only while one app is in front on the Mac (⌘J in VS Code, say).
  const front = app.front.id ? { ...app.front } : null;
  let scope = front ? front.id : '';
  const scopeNote = el('p', { class: 'note' });
  const showScope = () => { scopeNote.textContent = scope ? `Shows in the key row only while ${front.name} is in front on the Mac.` : 'Shows in the key row whatever app is in front.'; };
  const scopeSeg = front ? seg([['', 'Every app'], [front.id, 'Only ' + front.name]], scope, (v) => { scope = v; showScope(); renderSuggestions(); }) : null;
  showScope();
  const addBtn = el('button', { class: 'pill primary grow' }, 'Add to toolbar');
  const tryBtn = el('button', { class: 'pill' }, 'Try on Mac');

  const update = () => {
    const c = combo();
    preview.textContent = c ? prettyCombo(c) : 'Pick the keys';
    preview.classList.toggle('empty', !c);
    addBtn.disabled = tryBtn.disabled = !c;
  };
  const modRow = el('div', { class: 'mod-row' }, ...[['ctrl', '⌃ control'], ['opt', '⌥ option'], ['shift', '⇧ shift'], ['cmd', '⌘ command']].map(([m, l]) => {
    const b = el('button', { class: 'chip', 'aria-pressed': 'false' }, l);
    b.addEventListener('click', () => { haptic(); if (mods.has(m)) mods.delete(m); else mods.add(m); b.setAttribute('aria-pressed', mods.has(m)); update(); });
    return b;
  }));
  keyField.addEventListener('input', () => {
    const v = [...keyField.value].pop() || '';
    keyField.value = v;
    key = v.toLowerCase(); if (key === '+') key = '=';
    special.value = '';
    update();
  });
  special.addEventListener('change', () => { key = special.value; keyField.value = ''; update(); });
  tryBtn.addEventListener('click', () => { haptic(); sendCombo(combo()); });
  const addShortcut = (label, c) => {
    const s = { label: label || prettyCombo(c), combo: c };
    if (scope) Object.assign(s, { app: front.id, appName: front.name });
    prefs.shortcuts.push(s);
    savePrefs(); renderToolbar(); renderList(); renderSuggestions(); haptic();
    toast(scope ? `Added ${prettyCombo(c)} for ${front.name}` : `Added ${prettyCombo(c)} for every app`);
  };
  addBtn.addEventListener('click', () => {
    const c = combo(); if (!c) return;
    addShortcut(name.value.trim(), c);
    mods.clear(); key = ''; keyField.value = ''; special.value = ''; name.value = '';
    modRow.querySelectorAll('.chip').forEach((b) => b.setAttribute('aria-pressed', 'false'));
    update();
  });

  const list = el('div', { class: 'list' });
  const changed = () => { savePrefs(); renderToolbar(); renderList(); renderSuggestions(); };
  const renderList = () => {
    list.replaceChildren();
    if (!prefs.shortcuts.length) { list.append(el('p', { class: 'note' }, 'None yet. Shortcuts you add show up at the end of the key row.')); return; }
    // Grouped: every app first, then each app, the one in front before the others.
    const groups = new Map([['', 'Every app']]);
    if (front && prefs.shortcuts.some((s) => s.app === front.id)) groups.set(front.id, front.name);
    for (const s of prefs.shortcuts) if (s.app && !groups.has(s.app)) groups.set(s.app, s.appName || s.app);
    for (const [id, label] of groups) {
      const mine = prefs.shortcuts.filter((s) => (s.app || '') === id);
      if (!mine.length) continue;
      list.append(el('div', { class: 'section' }, id ? (id === front?.id ? label + ' · in front now' : label) : label));
      mine.forEach((s, j) => list.append(el('div', { class: 'row' },
        el('span', { class: 'tb', style: { minWidth: '52px' } }, prettyCombo(s.combo)),
        el('div', { class: 't' }, s.label),
        j > 0 ? el('button', { class: 'chip', 'aria-label': 'Move earlier', onclick: () => {
          const a = prefs.shortcuts.indexOf(s), b = prefs.shortcuts.indexOf(mine[j - 1]);
          [prefs.shortcuts[a], prefs.shortcuts[b]] = [prefs.shortcuts[b], prefs.shortcuts[a]]; changed();
        } }, '↑') : '',
        el('button', { class: 'chip', onclick: () => { prefs.shortcuts.splice(prefs.shortcuts.indexOf(s), 1); changed(); } }, 'Remove'))));
    }
  };

  const sugg = el('div', { class: 'sugg' });
  const renderSuggestions = () => {
    sugg.replaceChildren();
    const have = new Set(prefs.shortcuts.filter((s) => !s.app || s.app === scope).map((s) => s.combo));
    for (const [label, c] of SUGGESTED) {
      if (have.has(c)) continue;
      sugg.append(el('button', { class: 'chip', onclick: () => addShortcut(label, c) }, el('b', {}, prettyCombo(c)), ' ' + label));
    }
  };

  body.append(
    el('div', { class: 'section' }, 'Make one'),
    preview, modRow,
    el('div', { class: 'key-row' }, keyField, special),
    name,
    scopeSeg ? el('div', { style: { marginTop: '10px' } }, scopeSeg) : null, scopeNote,
    el('div', { class: 'compose-row', style: { marginTop: '10px' } }, tryBtn, addBtn),
    el('div', { class: 'section' }, 'On your toolbar'), list,
    el('div', { class: 'section' }, 'Quick add'), sugg);
  renderList(); renderSuggestions(); update();
}

function showToolbarEditor() {
  title('Toolbar keys');
  const list = el('div', { class: 'list' });
  const render = () => {
    list.replaceChildren();
    const ids = [...prefs.toolbar, ...Object.keys(ITEMS).filter((k) => !prefs.toolbar.includes(k))];
    for (const id of ids) {
      const it = ITEMS[id];
      const on = prefs.toolbar.includes(id);
      const lab = el('span', { class: 'tb', style: { minWidth: '44px' } });
      if (it.icon) lab.innerHTML = icon(it.icon); else lab.textContent = it.label;
      const i = prefs.toolbar.indexOf(id);
      list.append(el('div', { class: 'row' }, lab, el('div', { class: 't' }, it.title || it.label || id),
        on && i > 0 ? el('button', { class: 'chip', onclick: () => { prefs.toolbar.splice(i, 1); prefs.toolbar.splice(i - 1, 0, id); save(); } }, '↑') : '',
        switchInput(on, (v) => { if (v) prefs.toolbar.push(id); else prefs.toolbar = prefs.toolbar.filter((x) => x !== id); save(); })));
    }
  };
  const save = () => { savePrefs(); renderToolbar(); render(); };
  body.append(el('p', { class: 'note' }, 'Turn keys on or off. ↑ moves a key earlier.'),
    el('button', { class: 'row', onclick: () => openSheet('shortcuts') }, el('div', { class: 't' }, 'Your shortcuts', el('small', {}, 'Make your own key combinations'))),
    list);
  render();
}

export async function toggleSound() {
  const on = !prefs.sound;
  if (on) {
    const ok = await startAudio();
    if (!ok) { toast('This browser can\'t play the Mac\'s sound', { error: true }); return; }
  }
  prefs.sound = on;
  savePrefs();
  send({ t: 'audio', on });
  emit('sound', on);
}
