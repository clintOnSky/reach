// The phone as the Mac's microphone: for calls on the Mac while you're away from it.
// The Mac plays what it gets into "Reach Microphone", a virtual microphone that call apps can use.
import { app, send, haptic, toast, $, icon } from './core.js';
import { audioRunning } from './audio.js';

let stream = null, ctx = null, node = null;
let want = false;       // the user turned it on (kept across reconnects)
let live = false;       // the Mac said it's playing it

const btn = () => $('#btnVoice');

function render() {
  const b = btn();
  if (!b) return;
  b.innerHTML = icon('mic');
  b.classList.toggle('on', want);
  b.classList.toggle('live', live);
  b.setAttribute('aria-pressed', want ? 'true' : 'false');
  const label = live ? 'Microphone on: the Mac hears this phone. Tap to turn off.' : want ? 'Connecting the microphone…' : "Use this phone as the Mac's microphone";
  b.setAttribute('aria-label', label);
  b.title = label;
}

const installHelp = () => toast("Set it up on the Mac first: in Reach's menu, next to “Use the phone as this Mac's microphone”, click Install.", { ms: 8000 });

function setSession(record) {
  try {
    if (!navigator.audioSession) return;
    navigator.audioSession.type = record ? 'play-and-record' : audioRunning() ? 'playback' : 'auto';
  } catch {}
}

async function capture() {
  if (!navigator.mediaDevices?.getUserMedia) throw new Error('This browser can\'t use the microphone here.');
  setSession(true);
  stream = await navigator.mediaDevices.getUserMedia({
    audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: 1 },
  });
  const AC = window.AudioContext || window.webkitAudioContext;
  ctx = new AC({ latencyHint: 'interactive' });
  await ctx.audioWorklet.addModule('mic-worklet.js');
  node = new AudioWorkletNode(ctx, 'reach-mic', { numberOfInputs: 1, numberOfOutputs: 1, outputChannelCount: [1] });
  node.port.onmessage = (e) => {
    const ws = app.ws;
    // Drop sound rather than let it pile up on a slow network: the Mac keeps the delay short anyway.
    if (live && ws && ws.readyState === 1 && ws.bufferedAmount < 32768) ws.send(e.data);
  };
  ctx.createMediaStreamSource(stream).connect(node);
  // Keeps the worklet running in every browser; it outputs silence.
  const mute = ctx.createGain();
  mute.gain.value = 0;
  node.connect(mute).connect(ctx.destination);
  if (ctx.state !== 'running') await ctx.resume();
  for (const t of stream.getAudioTracks()) {
    t.addEventListener('ended', () => { if (want) { toast('The phone stopped the microphone.', { error: true }); stopMic(); } });
  }
}

function release() {
  try { node?.port.postMessage('stop'); node?.disconnect(); } catch {}
  stream?.getTracks().forEach((t) => t.stop());
  ctx?.close().catch(() => {});
  stream = ctx = node = null;
  setSession(false);
}

export async function startMic() {
  if (want) return;
  if (app.micInstalled === false) { installHelp(); return; }
  want = true; render();
  try {
    await capture();
  } catch (e) {
    want = false; release(); render();
    const denied = e && (e.name === 'NotAllowedError' || e.name === 'SecurityError');
    toast(denied ? 'Allow the microphone for this page in the browser\'s settings, then try again.' : 'Couldn\'t start the microphone: ' + (e?.message || e), { error: true, ms: 6000 });
    return;
  }
  if (!want) { release(); return; }   // turned off while it was starting
  send({ t: 'mic', on: true });
}

export function stopMic() {
  const was = want;
  want = false; live = false;
  release();
  render();
  if (was) send({ t: 'mic', on: false });
}

/// The Mac's answer to {t:'mic'}.
export function onMic(m) {
  if (!want) return;
  if (m.state === 'on') {
    const first = !live;
    live = true; render();
    if (first) {
      toast(m.asDefault ? 'The Mac is using this phone as its microphone' : 'Microphone on. In the call app, pick “Reach Microphone”.', { ms: 4000 });
      if (audioRunning()) setTimeout(() => toast('Tip: use headphones, so the other person doesn\'t hear the Mac\'s sound back.', { ms: 5000 }), 4200);
    }
    return;
  }
  stopMic();
  if (m.state === 'notInstalled') { app.micInstalled = false; installHelp(); }
  else if (m.state === 'noControl') toast('Control is turned off on the Mac, so it can\'t use this phone as its microphone.', { error: true, ms: 6000 });
  else if (m.state === 'error') toast('The Mac couldn\'t start Reach Microphone. Try Remove and Install again in Reach\'s menu.', { error: true, ms: 7000 });
}

/// After (re)connecting: pick up where it was.
export function micWelcome(m) {
  app.micInstalled = !!m.micInstalled;
  live = false;
  render();
  if (want) send({ t: 'mic', on: true });
}

export function micDisconnected() { if (live) { live = false; render(); } }

export function initMic() {
  render();
  btn()?.addEventListener('click', () => { haptic(); if (want) stopMic(); else startMic(); });
}
