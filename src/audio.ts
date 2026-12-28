// `<atlas-audio>` and `<atlas-video>` Custom Elements for `.spec` media figures.
// Decodes `data:audio/...;base64,...` assets directly in memory (pure-TS RIFF/WAVE
// PCM/Float parser + Web Audio API `decodeAudioData`, with a `Blob` `<audio>` fallback)
// so audio playback works reliably across Linux WebKitGTK custom schemes without
// hitting GStreamer `webkitwebsrc` `data:` URI failures.
// Spec: charter.SPC-29, ENG-1

const WAVEFORM_BARS = 36;

let sharedAudioCtx: AudioContext | null = null;
let activePlayer: AtlasAudioElement | null = null;

function getAudioContext(): AudioContext | null {
  if (sharedAudioCtx && sharedAudioCtx.state !== "closed") {
    return sharedAudioCtx;
  }
  const Ctor =
    window.AudioContext ??
    (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
  if (!Ctor) {
    return null;
  }
  try {
    sharedAudioCtx = new Ctor();
    return sharedAudioCtx;
  } catch {
    return null;
  }
}

export interface ParsedDataUrl {
  mime: string;
  buffer: ArrayBuffer;
  bytes: Uint8Array;
}

export function parseDataUrlBytes(dataUrl: string): ParsedDataUrl | null {
  if (!dataUrl.startsWith("data:")) {
    return null;
  }
  const marker = ";base64,";
  const markerIdx = dataUrl.indexOf(marker);
  if (markerIdx < 5) {
    return null;
  }
  const mime = dataUrl.slice(5, markerIdx).trim() || "application/octet-stream";
  const b64 = dataUrl.slice(markerIdx + marker.length).replace(/\s+/g, "");
  try {
    const binary = atob(b64);
    const buffer = new ArrayBuffer(binary.length);
    const bytes = new Uint8Array(buffer);
    for (let i = 0; i < binary.length; i++) {
      bytes[i] = binary.charCodeAt(i);
    }
    return { mime, buffer, bytes };
  } catch {
    return null;
  }
}

function readAscii4(view: DataView, offset: number): string {
  if (offset + 4 > view.byteLength) {
    return "";
  }
  return String.fromCharCode(
    view.getUint8(offset),
    view.getUint8(offset + 1),
    view.getUint8(offset + 2),
    view.getUint8(offset + 3),
  );
}

// Pure-TS decoder for uncompressed RIFF/WAVE (8/16/24/32-bit PCM & 32/64-bit IEEE float,
// including WAVE_FORMAT_EXTENSIBLE), avoiding OS GStreamer plugin dependencies for WAV cues.
export function tryDecodePcmWav(
  ctx: Pick<AudioContext, "createBuffer">,
  buffer: ArrayBuffer,
): AudioBuffer | null {
  if (buffer.byteLength < 44) {
    return null;
  }
  const view = new DataView(buffer);
  if (readAscii4(view, 0) !== "RIFF" || readAscii4(view, 8) !== "WAVE") {
    return null;
  }

  let formatTag = 0;
  let channels = 0;
  let sampleRate = 0;
  let bitsPerSample = 0;
  let dataOffset = -1;
  let dataLength = 0;

  let pos = 12;
  while (pos + 8 <= view.byteLength) {
    const chunkId = readAscii4(view, pos);
    const chunkSize = view.getUint32(pos + 4, true);
    const bodyStart = pos + 8;

    if (chunkId === "fmt " && chunkSize >= 16 && bodyStart + chunkSize <= view.byteLength) {
      let tag = view.getUint16(bodyStart, true);
      channels = view.getUint16(bodyStart + 2, true);
      sampleRate = view.getUint32(bodyStart + 4, true);
      bitsPerSample = view.getUint16(bodyStart + 14, true);
      if (tag === 0xfffe && chunkSize >= 40) {
        tag = view.getUint16(bodyStart + 24, true);
      }
      formatTag = tag;
    } else if (chunkId === "data") {
      dataOffset = bodyStart;
      dataLength = Math.min(chunkSize, view.byteLength - bodyStart);
      break;
    }

    const padded = chunkSize + (chunkSize & 1);
    if (padded < 0 || bodyStart + padded <= pos) {
      break;
    }
    pos = bodyStart + padded;
  }

  if (
    (formatTag !== 1 && formatTag !== 3) ||
    channels < 1 ||
    channels > 8 ||
    sampleRate < 4000 ||
    sampleRate > 384000 ||
    dataOffset < 0 ||
    dataLength <= 0
  ) {
    return null;
  }

  const bytesPerSample = bitsPerSample >> 3;
  if (
    (formatTag === 1 &&
      bytesPerSample !== 1 &&
      bytesPerSample !== 2 &&
      bytesPerSample !== 3 &&
      bytesPerSample !== 4) ||
    (formatTag === 3 && bytesPerSample !== 4 && bytesPerSample !== 8)
  ) {
    return null;
  }

  const frameStride = bytesPerSample * channels;
  const frameCount = Math.floor(dataLength / frameStride);
  if (frameCount <= 0) {
    return null;
  }

  let audioBuffer: AudioBuffer;
  try {
    audioBuffer = ctx.createBuffer(channels, frameCount, sampleRate);
  } catch {
    return null;
  }

  const channelArrays: Float32Array[] = [];
  for (let ch = 0; ch < channels; ch++) {
    channelArrays.push(audioBuffer.getChannelData(ch));
  }

  let cursor = dataOffset;
  for (let frame = 0; frame < frameCount; frame++) {
    for (let ch = 0; ch < channels; ch++) {
      let sample = 0;
      if (formatTag === 1) {
        if (bytesPerSample === 1) {
          sample = (view.getUint8(cursor) - 128) / 128;
        } else if (bytesPerSample === 2) {
          sample = view.getInt16(cursor, true) / 32768;
        } else if (bytesPerSample === 3) {
          const b0 = view.getUint8(cursor);
          const b1 = view.getUint8(cursor + 1);
          const b2 = view.getUint8(cursor + 2);
          const signed = ((b2 << 24) | (b1 << 16) | (b0 << 8)) >> 8;
          sample = signed / 8388608;
        } else {
          sample = view.getInt32(cursor, true) / 2147483648;
        }
      } else if (bytesPerSample === 4) {
        const f = view.getFloat32(cursor, true);
        sample = Number.isFinite(f) ? Math.max(-1, Math.min(1, f)) : 0;
      } else {
        const f = view.getFloat64(cursor, true);
        sample = Number.isFinite(f) ? Math.max(-1, Math.min(1, f)) : 0;
      }
      const target = channelArrays[ch];
      if (target) {
        target[frame] = sample;
      }
      cursor += bytesPerSample;
    }
  }

  return audioBuffer;
}

async function decodeAudioBuffer(ctx: AudioContext, buffer: ArrayBuffer): Promise<AudioBuffer> {
  const wav = tryDecodePcmWav(ctx, buffer);
  if (wav) {
    return wav;
  }
  return await ctx.decodeAudioData(buffer.slice(0));
}

function computeWaveformPeaks(audioBuffer: AudioBuffer, barCount: number): number[] {
  const totalSamples = audioBuffer.length;
  if (totalSamples <= 0 || barCount <= 0) {
    return Array.from({ length: Math.max(1, barCount) }, () => 0.25);
  }
  const ch0 = audioBuffer.getChannelData(0);
  const ch1 = audioBuffer.numberOfChannels > 1 ? audioBuffer.getChannelData(1) : null;
  const blockSize = Math.max(1, Math.floor(totalSamples / barCount));
  const rawPeaks: number[] = [];
  let maxPeak = 0.001;

  for (let i = 0; i < barCount; i++) {
    const start = i * blockSize;
    const end = i === barCount - 1 ? totalSamples : Math.min(totalSamples, start + blockSize);
    const stride = Math.max(1, Math.floor((end - start) / 256));
    let peak = 0;
    for (let s = start; s < end; s += stride) {
      const a = Math.abs(ch0[s] ?? 0);
      const b = ch1 ? Math.abs(ch1[s] ?? 0) : a;
      const amp = (a + b) * 0.5;
      if (amp > peak) {
        peak = amp;
      }
    }
    if (peak > maxPeak) {
      maxPeak = peak;
    }
    rawPeaks.push(peak);
  }

  return rawPeaks.map((p) => Math.max(0.16, Math.min(1, p / maxPeak)));
}

function formatSeconds(sec: number): string {
  if (!Number.isFinite(sec) || sec < 0) {
    return "0:00";
  }
  const whole = Math.floor(sec);
  const mins = Math.floor(whole / 60);
  const secs = whole % 60;
  return `${mins}:${secs < 10 ? "0" : ""}${secs}`;
}

const BaseHtmlElement = (
  typeof HTMLElement !== "undefined" ? HTMLElement : class {}
) as typeof HTMLElement;

export class AtlasAudioElement extends BaseHtmlElement {
  private loadedSrc: string | null = null;
  private loadSeq = 0;
  private audioBuffer: AudioBuffer | null = null;
  private sourceNode: AudioBufferSourceNode | null = null;
  private blobUrl: string | null = null;
  private playing = false;
  private scrubbing = false;
  private offsetSec = 0;
  private startedAtCtxTime = 0;
  private rafId: number | null = null;

  private playBtnEl: HTMLButtonElement | null = null;
  private timeEl: HTMLSpanElement | null = null;
  private waveEl: HTMLDivElement | null = null;
  private barEls: HTMLSpanElement[] = [];

  static get observedAttributes(): string[] {
    return ["data-src", "data-label"];
  }

  connectedCallback(): void {
    this.syncSource();
  }

  disconnectedCallback(): void {
    this.loadSeq++;
    this.loadedSrc = null;
    this.teardownPlayback();
    this.revokeBlob();
  }

  attributeChangedCallback(name: string, oldValue: string | null, newValue: string | null): void {
    if (oldValue === newValue) {
      return;
    }
    if (name === "data-src" && this.isConnected) {
      this.syncSource();
    }
  }

  pausePlayback(): void {
    if (!this.playing) {
      return;
    }
    const ctx = sharedAudioCtx;
    if (ctx && this.audioBuffer) {
      const elapsed = Math.max(0, ctx.currentTime - this.startedAtCtxTime);
      this.offsetSec = Math.min(this.audioBuffer.duration, this.offsetSec + elapsed);
    }
    this.stopSourceOnly();
    this.playing = false;
    if (activePlayer === this) {
      activePlayer = null;
    }
    this.updateProgressUi();
  }

  private get label(): string {
    return this.getAttribute("data-label") || "audio";
  }

  private revokeBlob(): void {
    if (this.blobUrl) {
      URL.revokeObjectURL(this.blobUrl);
      this.blobUrl = null;
    }
  }

  private stopSourceOnly(): void {
    if (this.rafId !== null) {
      cancelAnimationFrame(this.rafId);
      this.rafId = null;
    }
    if (this.sourceNode) {
      const node = this.sourceNode;
      this.sourceNode = null;
      node.onended = null;
      try {
        node.stop();
      } catch {
        // Already stopped.
      }
      try {
        node.disconnect();
      } catch {
        // Ignore disconnect error.
      }
    }
  }

  private teardownPlayback(): void {
    this.stopSourceOnly();
    this.playing = false;
    this.offsetSec = 0;
    this.audioBuffer = null;
    if (activePlayer === this) {
      activePlayer = null;
    }
  }

  private syncSource(): void {
    const src = this.getAttribute("data-src") ?? "";
    if (src === this.loadedSrc) {
      return;
    }
    this.loadedSrc = src;
    const seq = ++this.loadSeq;
    this.teardownPlayback();
    this.revokeBlob();

    if (!src) {
      this.renderError(`Missing audio asset (.spec/${this.label})`);
      return;
    }

    const parsed = parseDataUrlBytes(src);
    if (!parsed) {
      this.renderError(`Invalid audio data (.spec/${this.label})`);
      return;
    }
    if (parsed.bytes.byteLength === 0) {
      this.renderError(`Empty audio asset (.spec/${this.label})`);
      return;
    }

    const ctx = getAudioContext();
    if (!ctx) {
      this.mountNativeFallback(parsed);
      return;
    }

    this.renderLoading();
    void decodeAudioBuffer(ctx, parsed.buffer).then(
      (decoded) => {
        if (seq !== this.loadSeq || !this.isConnected) {
          return;
        }
        this.audioBuffer = decoded;
        this.offsetSec = 0;
        this.mountWebAudioPlayer(decoded);
      },
      () => {
        if (seq !== this.loadSeq || !this.isConnected) {
          return;
        }
        this.mountNativeFallback(parsed);
      },
    );
  }

  private renderLoading(): void {
    this.replaceChildren();
    const box = document.createElement("div");
    box.className = "atlas-audio-status mono";
    box.textContent = "Decoding audio…";
    this.appendChild(box);
  }

  private renderError(message: string): void {
    this.replaceChildren();
    const box = document.createElement("div");
    box.className = "atlas-audio-error mono";
    box.textContent = message;
    this.appendChild(box);
  }

  private mountNativeFallback(parsed: ParsedDataUrl): void {
    this.replaceChildren();
    this.revokeBlob();
    const blob = new Blob([parsed.buffer], { type: parsed.mime });
    const url = URL.createObjectURL(blob);
    this.blobUrl = url;

    const audio = document.createElement("audio");
    audio.className = "atlas-audio-native";
    audio.controls = true;
    audio.preload = "metadata";
    audio.src = url;
    audio.addEventListener("play", () => {
      if (activePlayer && activePlayer !== this) {
        activePlayer.pausePlayback();
      }
    });
    audio.addEventListener("error", () => {
      this.renderError(`Cannot decode audio (.spec/${this.label})`);
    });
    this.appendChild(audio);
  }

  private mountWebAudioPlayer(decoded: AudioBuffer): void {
    this.replaceChildren();
    const peaks = computeWaveformPeaks(decoded, WAVEFORM_BARS);

    const wrap = document.createElement("div");
    wrap.className = "atlas-audio-player";

    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "atlas-audio-btn";
    btn.setAttribute("aria-label", `Play ${this.label}`);
    btn.title = "Play / Pause";
    btn.textContent = "▶";
    btn.addEventListener("click", () => {
      void this.togglePlay();
    });

    const wave = document.createElement("div");
    wave.className = "atlas-audio-wave";
    wave.tabIndex = 0;
    wave.setAttribute("role", "slider");
    wave.setAttribute("aria-label", `Seek ${this.label}`);
    wave.setAttribute("aria-valuemin", "0");
    wave.setAttribute("aria-valuemax", String(Math.round(decoded.duration)));
    wave.setAttribute("aria-valuenow", "0");

    const bars: HTMLSpanElement[] = [];
    for (const peak of peaks) {
      const bar = document.createElement("span");
      bar.className = "atlas-audio-bar";
      bar.style.height = `${Math.round(peak * 100)}%`;
      wave.appendChild(bar);
      bars.push(bar);
    }

    wave.addEventListener("pointerdown", this.onWavePointerDown);
    wave.addEventListener("pointermove", this.onWavePointerMove);
    wave.addEventListener("pointerup", this.onWavePointerUp);
    wave.addEventListener("pointercancel", this.onWavePointerUp);
    wave.addEventListener("keydown", this.onWaveKeyDown);

    const time = document.createElement("span");
    time.className = "atlas-audio-time mono";

    wrap.append(btn, wave, time);
    this.appendChild(wrap);

    this.playBtnEl = btn;
    this.waveEl = wave;
    this.barEls = bars;
    this.timeEl = time;
    this.updateProgressUi();
  }

  private currentPositionSec(): number {
    const buf = this.audioBuffer;
    if (!buf) {
      return 0;
    }
    if (!this.playing || !sharedAudioCtx) {
      return Math.max(0, Math.min(buf.duration, this.offsetSec));
    }
    const elapsed = Math.max(0, sharedAudioCtx.currentTime - this.startedAtCtxTime);
    return Math.max(0, Math.min(buf.duration, this.offsetSec + elapsed));
  }

  private async togglePlay(): Promise<void> {
    if (this.playing) {
      this.pausePlayback();
      return;
    }
    await this.startPlaybackAt(this.offsetSec);
  }

  private async startPlaybackAt(targetOffset: number): Promise<void> {
    const buf = this.audioBuffer;
    const ctx = getAudioContext();
    if (!buf || !ctx) {
      return;
    }
    if (activePlayer && activePlayer !== this) {
      activePlayer.pausePlayback();
    }
    if (ctx.state === "suspended") {
      try {
        await ctx.resume();
      } catch {
        // Continue and attempt source playback.
      }
    }

    this.stopSourceOnly();
    const clamped =
      targetOffset >= buf.duration - 0.02 ? 0 : Math.max(0, Math.min(buf.duration, targetOffset));
    this.offsetSec = clamped;

    const source = ctx.createBufferSource();
    source.buffer = buf;
    source.connect(ctx.destination);
    source.onended = () => {
      if (this.sourceNode !== source) {
        return;
      }
      this.stopSourceOnly();
      this.playing = false;
      this.offsetSec = 0;
      if (activePlayer === this) {
        activePlayer = null;
      }
      this.updateProgressUi();
    };

    this.sourceNode = source;
    this.startedAtCtxTime = ctx.currentTime;
    this.playing = true;
    activePlayer = this;
    source.start(0, clamped);
    this.updateProgressUi();
    this.scheduleTick();
  }

  private scheduleTick(): void {
    if (this.rafId !== null) {
      cancelAnimationFrame(this.rafId);
    }
    const step = (): void => {
      if (!this.playing) {
        this.rafId = null;
        return;
      }
      this.updateProgressUi();
      this.rafId = requestAnimationFrame(step);
    };
    this.rafId = requestAnimationFrame(step);
  }

  private updateProgressUi(): void {
    const buf = this.audioBuffer;
    if (!buf) {
      return;
    }
    const pos = this.currentPositionSec();
    const dur = buf.duration;
    const ratio = dur > 0 ? Math.max(0, Math.min(1, pos / dur)) : 0;

    if (this.playBtnEl) {
      this.playBtnEl.textContent = this.playing ? "⏸" : "▶";
      this.playBtnEl.setAttribute(
        "aria-label",
        `${this.playing ? "Pause" : "Play"} ${this.label}`,
      );
    }
    if (this.timeEl) {
      this.timeEl.textContent = `${formatSeconds(pos)} / ${formatSeconds(dur)}`;
    }
    if (this.waveEl) {
      this.waveEl.setAttribute("aria-valuenow", String(Math.round(pos)));
    }
    const totalBars = this.barEls.length;
    const activeCount = ratio <= 0 ? 0 : Math.ceil(ratio * totalBars);
    for (let i = 0; i < totalBars; i++) {
      const bar = this.barEls[i];
      if (bar) {
        bar.classList.toggle("played", i < activeCount);
      }
    }
  }

  private seekFromClientX(clientX: number): void {
    const buf = this.audioBuffer;
    const wave = this.waveEl;
    if (!buf || !wave || buf.duration <= 0) {
      return;
    }
    const rect = wave.getBoundingClientRect();
    if (rect.width <= 0) {
      return;
    }
    const ratio = Math.max(0, Math.min(1, (clientX - rect.left) / rect.width));
    const nextSec = ratio * buf.duration;
    if (this.playing) {
      void this.startPlaybackAt(nextSec);
    } else {
      this.offsetSec = nextSec;
      this.updateProgressUi();
    }
  }

  private onWavePointerDown = (event: PointerEvent): void => {
    if (event.button !== 0) {
      return;
    }
    event.preventDefault();
    this.scrubbing = true;
    try {
      this.waveEl?.setPointerCapture(event.pointerId);
    } catch {
      // Ignore synthetic events.
    }
    this.seekFromClientX(event.clientX);
  };

  private onWavePointerMove = (event: PointerEvent): void => {
    if (!this.scrubbing) {
      return;
    }
    this.seekFromClientX(event.clientX);
  };

  private onWavePointerUp = (event: PointerEvent): void => {
    if (!this.scrubbing) {
      return;
    }
    this.scrubbing = false;
    try {
      if (this.waveEl?.hasPointerCapture(event.pointerId)) {
        this.waveEl.releasePointerCapture(event.pointerId);
      }
    } catch {
      // Ignore synthetic events.
    }
  };

  private onWaveKeyDown = (event: KeyboardEvent): void => {
    const buf = this.audioBuffer;
    if (!buf) {
      return;
    }
    if (event.key === " " || event.key === "Enter") {
      event.preventDefault();
      void this.togglePlay();
    } else if (event.key === "ArrowLeft" || event.key === "ArrowRight") {
      event.preventDefault();
      const delta = event.key === "ArrowRight" ? 2 : -2;
      const next = Math.max(0, Math.min(buf.duration, this.currentPositionSec() + delta));
      if (this.playing) {
        void this.startPlaybackAt(next);
      } else {
        this.offsetSec = next;
        this.updateProgressUi();
      }
    }
  };
}

export class AtlasVideoElement extends BaseHtmlElement {
  private loadedSrc: string | null = null;
  private blobUrl: string | null = null;

  static get observedAttributes(): string[] {
    return ["data-src", "data-label", "data-class"];
  }

  connectedCallback(): void {
    this.syncVideo();
  }

  disconnectedCallback(): void {
    this.loadedSrc = null;
    this.revokeBlob();
  }

  attributeChangedCallback(name: string, oldValue: string | null, newValue: string | null): void {
    if (oldValue === newValue || !this.isConnected) {
      return;
    }
    if (name === "data-src" || name === "data-class") {
      this.loadedSrc = null;
      this.syncVideo();
    }
  }

  private revokeBlob(): void {
    if (this.blobUrl) {
      URL.revokeObjectURL(this.blobUrl);
      this.blobUrl = null;
    }
  }

  private syncVideo(): void {
    const src = this.getAttribute("data-src") ?? "";
    if (src === this.loadedSrc) {
      return;
    }
    this.loadedSrc = src;
    this.revokeBlob();
    this.replaceChildren();

    const label = this.getAttribute("data-label") || "video";
    const parsed = parseDataUrlBytes(src);
    if (!parsed || parsed.bytes.byteLength === 0) {
      const err = document.createElement("div");
      err.className = "atlas-audio-error mono";
      err.textContent = `Empty or invalid video asset (.spec/${label})`;
      this.appendChild(err);
      return;
    }

    const blob = new Blob([parsed.buffer], { type: parsed.mime });
    const url = URL.createObjectURL(blob);
    this.blobUrl = url;

    const video = document.createElement("video");
    const extraClass = this.getAttribute("data-class") ?? "";
    if (extraClass) {
      video.className = extraClass;
    }
    video.controls = true;
    video.preload = "metadata";
    video.style.maxWidth = "100%";
    video.style.borderRadius = "6px";
    video.src = url;
    video.addEventListener("error", () => {
      this.replaceChildren();
      const err = document.createElement("div");
      err.className = "atlas-audio-error mono";
      err.textContent = `Cannot decode video (.spec/${label})`;
      this.appendChild(err);
    });
    this.appendChild(video);
  }
}

export function registerAtlasAudio(): void {
  if (!customElements.get("atlas-audio")) {
    customElements.define("atlas-audio", AtlasAudioElement);
  }
  if (!customElements.get("atlas-video")) {
    customElements.define("atlas-video", AtlasVideoElement);
  }
}
