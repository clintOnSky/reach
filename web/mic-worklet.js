// The phone's microphone, turned into 20 ms chunks of 24 kHz mono 16-bit sound for the Mac.
// Each chunk is posted as a ready-to-send message: byte 0 is the type (5), then the samples, little-endian.
const RATE = 24000, CHUNK = 480;

class ReachMic extends AudioWorkletProcessor {
  constructor() {
    super();
    this.step = sampleRate / RATE;   // input samples per output sample
    this.pos = 0;                    // where the next output sample falls, between prev (0) and this sample (1)
    this.prev = 0;
    this.lp = 0;
    // A gentle low-pass first, so sound above 12 kHz doesn't fold back down when it drops to 24 kHz.
    this.a = 1 - Math.exp(-2 * Math.PI * Math.min(10000, RATE * 0.45) / sampleRate);
    this.buf = new Int16Array(CHUNK);
    this.n = 0;
    this.on = true;
    this.port.onmessage = (e) => { if (e.data === 'stop') this.on = false; };
  }

  process(inputs) {
    if (!this.on) return false;
    const ch = inputs[0] && inputs[0][0];
    if (!ch) return true;
    for (let i = 0; i < ch.length; i++) {
      const x = (this.lp += this.a * (ch[i] - this.lp));
      while (this.pos <= 1) {
        const v = this.prev + (x - this.prev) * this.pos;
        this.buf[this.n++] = v >= 1 ? 32767 : v <= -1 ? -32768 : Math.round(v * 32767);
        if (this.n === CHUNK) this.flush();
        this.pos += this.step;
      }
      this.pos -= 1;
      this.prev = x;
    }
    return true;
  }

  flush() {
    const out = new Uint8Array(1 + CHUNK * 2);
    out[0] = 5;
    const dv = new DataView(out.buffer);
    for (let i = 0; i < CHUNK; i++) dv.setInt16(1 + i * 2, this.buf[i], true);
    this.port.postMessage(out.buffer, [out.buffer]);
    this.n = 0;
  }
}

registerProcessor('reach-mic', ReachMic);
