// Starts the app: pairs if needed, keeps the connection to the Mac alive, and routes what the Mac sends.
import { app, prefs, savePrefs, send, haptic, toast, $, el, icon, token, deviceName, on } from './core.js';
import * as view from './view.js';
import { initControls, setPanel, setFront } from './controls.js';
import { initSheets, initFiles, onApps, onIcons, onMenus, onClip, onShot, toggleSound, closeSheet } from './sheets.js';
import { pushAudio, startAudio, audioRunning } from './audio.js';
import { initMic, onMic, micWelcome, micDisconnected } from './mic.js';
import { initTV, tvOn, tvWelcome, tvDisconnected, onSleepTimer } from './tv.js';

const overlay = $('#overlay');
let retry = 0;
let retryTimer = null;
let stopped = false;     // don't reconnect (kicked, signed out)
let wakeLock = null;
let lastPong = 0;

// ---- Overlay ----

function showOverlay({ title, text = '', ic = 'mac', spinner = false, code = false, buttons = [] }) {
  overlay.classList.remove('hidden');
  $('#ovTitle').textContent = title;
  $('#ovText').textContent = text;
  $('#ovIcon').innerHTML = spinner ? '<div class="spinner"></div>' : icon(ic);
  $('#ovCode').classList.toggle('hidden', !code);
  const box = $('#ovButtons');
  box.replaceChildren(...buttons.map(([label, fn, cls = '']) => el('button', { class: 'pill ' + cls, onclick: fn }, label)));
  if (code) setTimeout(() => $('#codeInput').focus(), 100);
}
const hideOverlay = () => overlay.classList.add('hidden');

// ---- Pairing ----

async function pair(code) {
  showOverlay({ title: 'Tap Allow on your Mac', text: 'Your Mac is asking whether this device may control it.', spinner: true });
  try {
    const r = await fetch('/api/pair', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ code, name: deviceName() }) });
    const j = await r.json().catch(() => ({}));
    if (!r.ok || !j.token) { askForCode(j.error || 'That didn\'t work. Try the code again.'); return; }
    token.set(j.token);
    haptic('medium');
    stopped = false;
    connect();
  } catch (e) {
    askForCode('Couldn\'t reach the Mac. Is Reach running and on the same Wi-Fi?');
  }
}

function askForCode(msg) {
  stopped = true;
  showOverlay({
    title: 'Pair with your Mac', ic: 'phone', code: true,
    text: msg || 'Enter the 6-digit code from Reach in your Mac\'s menu bar.',
    buttons: [['Pair', () => submitCode(), 'primary']],
  });
}

function submitCode() {
  const v = $('#codeInput').value.replace(/\D/g, '');
  if (v.length === 6) pair(v);
}

$('#codeInput').addEventListener('input', (e) => {
  const v = e.target.value.replace(/\D/g, '').slice(0, 6);
  e.target.value = v;
  if (v.length === 6) pair(v);
});

// ---- Connection ----

function connect() {
  clearTimeout(retryTimer);
  if (app.ws && app.ws.readyState <= 1) return;
  if (!token.get()) { askForCode(); return; }
  if (!app.live) showOverlay({ title: 'Connecting…', text: /ReachTV/.test(navigator.userAgent) ? '' : location.hostname, spinner: true });
  // The Reach TV app serves the page from the TV itself over plain http (it carries the connection on to the Mac securely).
  const ws = new WebSocket(`${location.protocol === 'https:' ? 'wss' : 'ws'}://${location.host}/ws`);
  ws.binaryType = 'arraybuffer';
  app.ws = ws;
  ws.onopen = () => {
    retry = 0;
    lastPong = performance.now();
    send({ t: 'hello', token: token.get(), name: deviceName(), h264: view.canDecodeH264(), quality: prefs.quality,
      audio: prefs.sound && audioRunning(), display: prefs.display || 0, remote: !!prefs.remote, takeover: false });
  };
  ws.onmessage = (e) => (typeof e.data === 'string' ? onText(e.data) : onBinary(e.data));
  ws.onclose = () => {
    if (app.ws !== ws) return;
    app.ws = null;
    app.live = false;
    micDisconnected();
    tvDisconnected();
    setDot('off');
    view.resetVideo();
    if (stopped) return;
    const delay = Math.min(500 * 2 ** retry, 5000);
    retry++;
    if (retry > 2) showOverlay({ title: 'Reconnecting…', text: `Can't reach ${app.mac || 'the Mac'}. Check that it's awake, on the same network, and Reach is running.`, spinner: true,
      buttons: [['Try now', () => { retry = 0; connect(); }]] });
    retryTimer = setTimeout(connect, delay);
  };
}

function onBinary(buf) {
  const b = new Uint8Array(buf);
  const type = b[0], key = (b[1] & 1) === 1;
  const ts = ((b[2] << 24) | (b[3] << 16) | (b[4] << 8) | b[5]) >>> 0;
  const data = b.subarray(6);
  if (type === 3) pushAudio(data);
  else view.frame(type, key, ts, data);
}

function onText(text) {
  let m;
  try { m = JSON.parse(text); } catch { return; }
  switch (m.t) {
    case 'cur': view.serverCursor(m.x, m.y, m.s, m.v); break;
    case 'vcfg': view.configure(m); break;
    case 'curimg': view.cursorImage(m); break;
    case 'welcome': if (staleVersion(m.version)) return; welcome(m); break;
    case 'pong': app.rtt = performance.now() - m.ts; lastPong = performance.now(); setDot(app.rtt > 150 ? 'slow' : 'ok'); break;
    case 'state': setLocked(m.locked); break;
    case 'clip': onClip(m); break;
    case 'front': setFront(m.app, m.appName); break;
    case 'shot': onShot(m); break;
    case 'mic': onMic(m); break;
    case 'apps': onApps(m); break;
    case 'icons': onIcons(m); break;
    case 'menus': onMenus(m); break;
    case 'sleeptimer': onSleepTimer(m); break;
    case 'toast': toast(m.msg); break;
    case 'error': toast(m.msg, { error: true, ms: 6000 }); break;
    case 'busy':
      showOverlay({ title: 'Mac in use', ic: 'mac', text: `${m.name} is connected to this Mac right now.`,
        buttons: [['Take over', () => { send({ t: 'takeover' }); showOverlay({ title: 'Connecting…', spinner: true }); }, 'primary'], ['Wait', () => { stopped = true; app.ws?.close(); showRetry('Not connected'); }]] });
      break;
    case 'kicked':
      stopped = true;
      showRetry(m.msg || 'Disconnected');
      break;
    case 'auth':
      token.clear();
      askForCode(m.msg);
      break;
  }
}

function showRetry(text) {
  showOverlay({ title: 'Disconnected', ic: 'mac', text, buttons: [['Reconnect', () => { stopped = false; retry = 0; connect(); }, 'primary']] });
}

function welcome(m) {
  // The Mac can change display by itself (the pointer was pushed onto another one): reconnect to that one.
  if (m.displayId && prefs.display !== m.displayId) { prefs.display = m.displayId; savePrefs(); }
  Object.assign(app, { live: true, mac: m.mac, displays: m.displays, displayId: m.displayId, control: m.control,
    accessibility: m.accessibility, passwordSaved: m.password, soundAllowed: m.sound, layout: m.layout, gestures: m.gestures });
  // Scroll the way the Mac's own trackpad does, until the user picks otherwise here.
  if (typeof m.natural === 'boolean' && !prefs.naturalChosen && prefs.natural !== m.natural) { prefs.natural = m.natural; savePrefs(); }
  if (m.app) setFront(m.app, m.appName);
  micWelcome(m);
  $('#macLabel').textContent = m.mac;
  document.title = m.mac + ' · Reach';
  hideOverlay();
  setDot('ok');
  setLocked(m.locked);
  view.layout();
  tvWelcome(m);
  if (!m.controlAllowed) toast('Control is turned off on the Mac. You can watch, but not click or type.', { ms: 5000 });
  else if (!m.accessibility) toast('Reach needs Accessibility permission on the Mac to click and type. Allow it in Reach\'s menu.', { error: true, ms: 7000 });
  keepAwake();
}

function setLocked(locked) {
  app.locked = locked;
  $('#lockedBanner').classList.toggle('hidden', !locked);
}

function setDot(state) { $('#dot').className = 'dot ' + state; }

// ---- Keep alive and wake ----

setInterval(() => {
  if (!app.ws || app.ws.readyState !== 1) return;
  send({ t: 'ping', ts: performance.now() });
  // No answer for a while: the connection is dead even if the socket hasn't noticed.
  if (app.live && lastPong && performance.now() - lastPong > 7000) { lastPong = 0; app.ws.close(); }
}, 2000);

async function keepAwake() {
  try { if ('wakeLock' in navigator && !wakeLock && !document.hidden) { wakeLock = await navigator.wakeLock.request('screen'); wakeLock.addEventListener('release', () => { wakeLock = null; }); } } catch {}
}

document.addEventListener('visibilitychange', () => {
  if (document.hidden) return;
  keepAwake();
  if (!stopped && (!app.ws || app.ws.readyState > 1)) { retry = 0; connect(); }
  else send({ t: 'kf' });
  if (prefs.sound) startAudio();
});

// ---- Bar ----

function renderSound() {
  const b = $('#btnSound');
  b.innerHTML = icon(prefs.sound ? 'soundOn' : 'soundOff');
  b.classList.toggle('on', !!prefs.sound);
}

// ---- Remote ----
// Remote only: the Mac stops capturing its screen and sound, and the screen area becomes a media remote.
// Protected video (the Apple TV app, Netflix in Safari…) goes black on the Mac while its screen is captured.
function initRemote() {
  const btn = $('#btnRemote'), pad = $('#remotePad');
  btn.innerHTML = icon('remote');
  // Buttons that keep going while held (volume, skipping).
  const button = (ic, label, act, { big = false, repeat = false, text = '' } = {}) => {
    const b = el('button', { class: 'r-btn' + (big ? ' big' : ''), 'aria-label': label, title: label });
    b.innerHTML = icon(ic) + (text ? `<span>${text}</span>` : '');
    let timer = 0;
    const stop = () => { clearTimeout(timer); timer = 0; b.classList.remove('down'); };
    b.addEventListener('pointerdown', (e) => {
      e.preventDefault(); haptic(); act(); b.classList.add('down');
      if (repeat) { const go = (ms) => { timer = setTimeout(() => { act(); go(110); }, ms); }; go(450); }
    });
    for (const t of ['pointerup', 'pointercancel', 'pointerleave']) b.addEventListener(t, stop);
    b.addEventListener('contextmenu', (e) => e.preventDefault());
    return b;
  };
  const media = (k) => () => send({ t: 'media', k });
  const key = (code, mods = []) => () => send({ t: 'key', code, mods });
  pad.querySelector('.remote-main').append(
    button('back', 'Back (←)', key(123), { repeat: true }),
    button('playPause', 'Play / pause', media('play'), { big: true }),
    button('fwd', 'Forward (→)', key(124), { repeat: true }));
  $('#remoteRow1').append(
    button('prev', 'Previous', media('prev')),
    button('volDown', 'Volume down', media('voldown'), { repeat: true }),
    button('mute', 'Mute', media('mute')),
    button('volUp', 'Volume up', media('volup'), { repeat: true }),
    button('next', 'Next', media('next')));
  $('#remoteRow2').append(
    button('close', 'Esc', key(53), { text: 'Esc' }),
    button('full', 'Full screen (⌃⌘F)', key(3, ['ctrl', 'cmd']), { text: 'Full screen' }),
    button('play', 'Space', key(49), { text: 'Space' }));

  const apply = () => {
    const on = !!prefs.remote && !tvOn();
    $('#app').classList.toggle('remote', on);
    pad.classList.toggle('hidden', !on);
    btn.classList.toggle('on', on);
    btn.setAttribute('aria-pressed', on);
    if (on) view.resetVideo();
    view.layout();
  };
  btn.addEventListener('click', () => {
    haptic();
    prefs.remote = !prefs.remote;
    savePrefs();
    apply();
    send({ t: 'remote', on: prefs.remote });
    toast(prefs.remote ? 'Remote on' : 'Showing the Mac\'s screen');
  });
  // TV mode turns remote mode on and off from its own controls.
  on('remote', apply);
  apply();
}

// ---- Full screen ----
// Two kinds. "Hide controls" hides Reach's controls and, where the browser allows it, the browser's
// own bars and the phone's status bar too. The buttons fade after a few seconds and come back on any
// touch; touches still reach the Mac. "Hide the browser's bars" only takes the browser's bars away and
// keeps every Reach control. Android's back gesture leaves either.
function initFull() {
  const appEl = $('#app'), ctl = $('#fullCtl'), fillBtn = $('#btnFill');
  let idleTimer = 0;
  const poke = () => { ctl.classList.remove('idle'); clearTimeout(idleTimer); idleTimer = setTimeout(() => ctl.classList.add('idle'), 3000); };
  const renderFill = () => {
    const on = view.filling();
    fillBtn.innerHTML = icon(on ? 'fit' : 'fill');
    fillBtn.setAttribute('aria-label', on ? 'Fit the whole screen' : 'Fill the screen');
  };
  const isFull = () => appEl.classList.contains('full');
  async function enter() {
    appEl.classList.add('full'); ctl.classList.remove('hidden'); renderFill(); poke(); keepAwake();
    const root = document.documentElement;
    try { await (root.requestFullscreen?.({ navigationUI: 'hide' }) ?? root.webkitRequestFullscreen?.()); } catch {}
  }
  function leave() {
    if (!isFull()) return;
    appEl.classList.remove('full'); ctl.classList.add('hidden'); clearTimeout(idleTimer);
    if (view.filling()) view.setFill(false);
    // Coming back from "Hide controls" keeps the browser's bars away if they were hidden before it.
    if (!barsAway && browserFull()) exitBrowserFull();
  }
  $('#btnFull').addEventListener('click', () => { haptic(); enter(); });
  $('#btnShowDeck').addEventListener('click', () => { haptic(); leave(); });
  fillBtn.addEventListener('click', () => { haptic(); view.setFill(!view.filling()); renderFill(); poke(); });

  // Browser's bars only.
  const chromeBtn = $('#btnChrome');
  const root = document.documentElement;
  const browserFull = () => !!(document.fullscreenElement || document.webkitFullscreenElement);
  const exitBrowserFull = () => { try { (document.exitFullscreen?.() ?? document.webkitExitFullscreen?.())?.catch?.(() => {}); } catch {} };
  const canHideBars = !!(document.fullscreenEnabled || document.webkitFullscreenEnabled) && !!(root.requestFullscreen || root.webkitRequestFullscreen);
  // Opened from the Home Screen there are no browser bars to hide.
  const installed = matchMedia('(display-mode: standalone), (display-mode: fullscreen)').matches || navigator.standalone === true;
  let barsAway = false;
  const renderChrome = () => {
    const on = browserFull();
    chromeBtn.innerHTML = icon(on ? 'unwide' : 'wide');
    chromeBtn.classList.toggle('on', on);
    const label = on ? "Show the browser's bars" : "Hide the browser's bars";
    chromeBtn.setAttribute('aria-label', label);
    chromeBtn.title = on ? label : label + " (keeps Reach's controls)";
  };
  chromeBtn.classList.toggle('hidden', installed);
  renderChrome();
  const iphoneHelp = () => toast(/iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.maxTouchPoints > 1 && /Mac/.test(navigator.userAgent))
    ? "iPhone browsers can't hide their bars for a page. Add Reach to your Home Screen (Share, then Add to Home Screen) and open it from there: it has no browser bars at all."
    : "This browser won't hide its bars. Add Reach to your Home Screen and open it from there instead.", { ms: 7000 });
  chromeBtn.addEventListener('click', async () => {
    haptic();
    if (browserFull()) { barsAway = false; exitBrowserFull(); return; }
    if (!canHideBars) { iphoneHelp(); return; }
    barsAway = true;
    try { await (root.requestFullscreen?.({ navigationUI: 'hide' }) ?? root.webkitRequestFullscreen?.()); }
    catch { barsAway = false; iphoneHelp(); }
    keepAwake(); renderChrome();
  });

  // Leaving the browser's full screen (back gesture, Esc) leaves Reach's too.
  const fsChange = () => {
    if (!browserFull()) { barsAway = false; leave(); }
    renderChrome();
  };
  document.addEventListener('fullscreenchange', fsChange);
  document.addEventListener('webkitfullscreenchange', fsChange);
  $('#stage').addEventListener('pointerdown', () => { if (isFull()) poke(); }, true);
}

function initBar() {
  const TAB_ICONS = { 'ic-pad': 'pad', 'ic-kbd': 'kbd', 'ic-type': 'type', 'ic-apps': 'apps', 'ic-cmd': 'cmd', 'ic-more': 'more' };
  document.querySelectorAll('#tabs .ic').forEach((i) => {
    const k = [...i.classList].find((c) => TAB_ICONS[c]);
    if (k) i.innerHTML = icon(TAB_ICONS[k]);
  });
  renderSound();
  $('#btnSound').addEventListener('click', async () => { haptic(); await toggleSound(); renderSound(); });
  // Landscape: which side the controls sit on.
  const applySide = () => $('#app').classList.toggle('controls-left', prefs.controlsSide === 'left');
  applySide();
  $('#btnSwap').innerHTML = icon('swap');
  $('#btnSwap').addEventListener('click', () => {
    haptic();
    prefs.controlsSide = prefs.controlsSide === 'left' ? 'right' : 'left';
    savePrefs(); applySide();
  });
  on('side', applySide);
  $('#btnFull').innerHTML = icon('full');
  $('#btnShowDeck').innerHTML = icon('unfull');
  $('#btnZoomReset').innerHTML = icon('fit');
  $('#btnZoomReset').addEventListener('click', () => { haptic(); view.resetZoom(); });
  initFull();
  initMic();
  initRemote();
  $('#btnUnlock').addEventListener('click', () => { haptic(); send({ t: 'sys', a: 'unlock' }); });
  $('#macName').addEventListener('click', () => {
    const d = view.currentDisplay();
    toast(`${app.mac} · ${app.rtt ? Math.round(app.rtt) + ' ms' : '…'}${d ? ` · ${Math.round(d.w)}×${Math.round(d.h)}` : ''} · ${view.fps()} fps`);
  });
  on('zoom', (s) => $('#btnZoomReset').classList.toggle('hidden', s <= 1.01));
  // Reconnect asking for JPEG pictures: smoother video needs a browser that can play H.264.
  on('nodecode', () => { toast('Switched to compatibility video for this browser.'); if (app.ws) app.ws.close(); });
}

// ---- Start ----

function boot() {
  if (!window.isSecureContext) {
    showOverlay({ title: 'Open the secure address', ic: 'warn', text: 'Reach needs its https address. Open the setup page from the QR code in Reach\'s menu on the Mac.' });
    return;
  }
  initTV();
  initBar();
  initControls();
  initSheets();
  initFiles();
  // Arriving from the setup page with a code: pair straight away.
  const m = location.hash.match(/c=(\d{6})/);
  if (m) {
    history.replaceState(null, '', location.pathname);
    if (!token.get()) { pair(m[1]); return; }
  }
  connect();
}

// A home-screen app can stay open in the background for weeks (iOS resumes it instead of loading it again), so
// after Reach on the Mac is updated it would keep running the old page. The Mac says its version on every
// connection: the first one is the version this page came with; a different one later means reload.
let pageVersion = null;
function staleVersion(v) {
  if (!v) return false;
  if (pageVersion === null) { pageVersion = v; return false; }
  if (v === pageVersion) return false;
  location.reload();
  return true;
}

if ('serviceWorker' in navigator) navigator.serviceWorker.register('sw.js').catch(() => {});
boot();

export { setPanel, closeSheet };
