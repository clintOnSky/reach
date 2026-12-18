// Mac sound on the phone. The AudioContext can only start from a tap, so turning sound on is always a tap.
let ctx = null;
let node = null;
let ready = false;

export async function startAudio() {
  try {
    if (navigator.audioSession) navigator.audioSession.type = 'playback'; // play even with the iPhone's silent switch on
  } catch {}
  if (!ctx) {
    const AC = window.AudioContext || window.webkitAudioContext;
    if (!AC) return false;
    ctx = new AC({ latencyHint: 'interactive' });
    try {
      await ctx.audioWorklet.addModule('audio-worklet.js');
      node = new AudioWorkletNode(ctx, 'reach-player', { outputChannelCount: [2] });
      node.connect(ctx.destination);
      ready = true;
    } catch (e) {
      console.warn('audio', e);
      return false;
    }
  }
  if (ctx.state !== 'running') { try { await ctx.resume(); } catch {} }
  return ready;
}

export function stopAudio() {
  if (ctx && ctx.state === 'running') ctx.suspend();
}

export function pushAudio(data) {
  if (!ready || !ctx || ctx.state !== 'running') return;
  // Copy into its own buffer so it can be handed to the worklet thread.
  const copy = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
  node.port.postMessage(copy, [copy]);
}

export const audioRunning = () => !!ctx && ctx.state === 'running';
