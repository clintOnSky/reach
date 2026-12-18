// Plays the Mac's sound: 24 kHz mono 16-bit samples arrive in chunks; this keeps a small buffer
// (about 80 ms) to ride out network jitter and resamples to the phone's output rate.
class ReachPlayer extends AudioWorkletProcessor {
  constructor() {
    super();
    this.buf = new Float32Array(24000 * 2); // 2 s ring
    this.read = 0;
    this.write = 0;
    this.count = 0;
    this.pos = 0;           // fractional read position
    this.ratio = 24000 / sampleRate;
    this.started = false;
    this.target = 24000 * 0.08;
    this.port.onmessage = (e) => this.push(e.data);
  }

  push(ab) {
    const s16 = new Int16Array(ab);
    const n = s16.length;
    const cap = this.buf.length;
    // Too far behind (e.g. after the phone stalled): drop the backlog to stay live.
    if (this.count + n > 24000 * 0.35) { this.read = this.write; this.count = 0; this.started = false; }
    for (let i = 0; i < n; i++) {
      this.buf[this.write] = s16[i] / 32768;
      this.write = (this.write + 1) % cap;
    }
    this.count = Math.min(this.count + n, cap);
  }

  process(_inputs, outputs) {
    const out = outputs[0];
    const ch0 = out[0];
    const cap = this.buf.length;
    if (!this.started && this.count >= this.target) this.started = true;
    if (!this.started) { for (const ch of out) ch.fill(0); return true; }
    for (let i = 0; i < ch0.length; i++) {
      if (this.count < 2) { this.started = false; ch0.fill(0, i); break; }
      const a = this.buf[this.read];
      const b = this.buf[(this.read + 1) % cap];
      ch0[i] = a + (b - a) * this.pos;
      this.pos += this.ratio;
      while (this.pos >= 1) { this.pos -= 1; this.read = (this.read + 1) % cap; this.count--; }
    }
    for (let c = 1; c < out.length; c++) out[c].set(ch0);
    return true;
  }
}

registerProcessor('reach-player', ReachPlayer);
