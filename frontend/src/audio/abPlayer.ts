/**
 * Synchronized, click-free Web Audio API A/B/Reference Player.
 *
 * Keeps Master, Original (Target), and Reference buffers time-aligned so switching
 * A/B sources uses a smooth 20ms gain crossfade with zero glitch and optional
 * scientific loudness matching.
 */

import type { ABGains, ABSource } from '../types';

export interface LiveMeterSnapshot {
  peakL: number; // 0..1
  peakR: number; // 0..1
  rmsL: number;
  rmsR: number;
  correlation: number; // -1..1
}

function dbToLin(db: number): number {
  return Math.pow(10, db / 20);
}

export class ABPlayer {
  private ctx: AudioContext | null = null;
  private buffers: Record<ABSource, AudioBuffer | null> = {
    master: null,
    target: null,
    reference: null,
  };
  private sources: Record<ABSource, AudioBufferSourceNode | null> = {
    master: null,
    target: null,
    reference: null,
  };
  private gains: Record<ABSource, GainNode | null> = {
    master: null,
    target: null,
    reference: null,
  };

  private masterBus: GainNode | null = null;
  private splitter: ChannelSplitterNode | null = null;
  private analyserL: AnalyserNode | null = null;
  private analyserR: AnalyserNode | null = null;
  private bufL = new Float32Array(1024);
  private bufR = new Float32Array(1024);

  private activeSource: ABSource = 'master';
  private gainMatchEnabled = true;
  private abGains: ABGains = { master_db: 0, target_db: 0, reference_db: 0 };
  private volume = 0.9;

  private isPlaying = false;
  private startCtxTime = 0;
  private offsetSec = 0;

  private loopEnabled = false;
  private loopStart = 0;
  private loopEnd = 0;

  private ensureContext(): AudioContext {
    if (!this.ctx) {
      this.ctx = new AudioContext();
      this.masterBus = this.ctx.createGain();
      this.masterBus.gain.value = this.volume;

      this.splitter = this.ctx.createChannelSplitter(2);
      this.analyserL = this.ctx.createAnalyser();
      this.analyserR = this.ctx.createAnalyser();
      this.analyserL.fftSize = 1024;
      this.analyserR.fftSize = 1024;

      this.masterBus.connect(this.ctx.destination);
      this.masterBus.connect(this.splitter);
      this.splitter.connect(this.analyserL, 0);
      this.splitter.connect(this.analyserR, 1);

      for (const k of ['master', 'target', 'reference'] as ABSource[]) {
        const g = this.ctx.createGain();
        g.gain.value = 0;
        g.connect(this.masterBus);
        this.gains[k] = g;
      }
    }
    return this.ctx;
  }

  async loadBufferFromBytes(kind: ABSource, arrayBuf: ArrayBuffer): Promise<number> {
    const ctx = this.ensureContext();
    const audioBuf = await ctx.decodeAudioData(arrayBuf.slice(0));
    const wasPlaying = this.isPlaying;
    const curTime = this.getCurrentTime();
    this.buffers[kind] = audioBuf;

    if (wasPlaying) {
      this.play(curTime);
    }
    return audioBuf.duration;
  }

  clearBuffer(kind: ABSource): void {
    this.buffers[kind] = null;
    if (this.sources[kind]) {
      try {
        this.sources[kind]?.stop();
      } catch {
        // ignore
      }
      this.sources[kind] = null;
    }
  }

  hasBuffer(kind: ABSource): boolean {
    return this.buffers[kind] !== null;
  }

  getDuration(): number {
    const primary = this.buffers.master ?? this.buffers.target ?? this.buffers.reference;
    return primary ? primary.duration : 0;
  }

  getCurrentTime(): number {
    const dur = this.getDuration();
    if (dur <= 0) return 0;
    if (!this.isPlaying || !this.ctx) return Math.min(this.offsetSec, dur);

    const elapsed = this.ctx.currentTime - this.startCtxTime;
    const raw = this.offsetSec + elapsed;
    if (this.loopEnabled && this.loopEnd > this.loopStart + 0.25) {
      const span = this.loopEnd - this.loopStart;
      if (raw >= this.loopStart) {
        return this.loopStart + ((raw - this.loopStart) % span);
      }
    }
    if (raw >= dur) {
      this.stopNodes();
      this.isPlaying = false;
      this.offsetSec = 0;
      return 0;
    }
    return raw;
  }

  getIsPlaying(): boolean {
    return this.isPlaying;
  }

  setVolume(vol: number): void {
    this.volume = Math.max(0, Math.min(1.2, vol));
    if (this.masterBus && this.ctx) {
      this.masterBus.gain.setTargetAtTime(this.volume, this.ctx.currentTime, 0.015);
    }
  }

  setABGains(gains: ABGains): void {
    this.abGains = gains;
    this.updateGainRouting();
  }

  setGainMatch(enabled: boolean): void {
    this.gainMatchEnabled = enabled;
    this.updateGainRouting();
  }

  setActiveSource(source: ABSource): void {
    this.activeSource = source;
    this.updateGainRouting();
  }

  setLoop(enabled: boolean, startSec: number, endSec: number): void {
    const wasPlaying = this.isPlaying;
    const cur = this.getCurrentTime();
    this.loopEnabled = enabled;
    this.loopStart = Math.max(0, startSec);
    this.loopEnd = Math.max(0, endSec);
    if (wasPlaying) {
      this.play(cur);
    }
  }

  private targetGainFor(kind: ABSource): number {
    if (kind !== this.activeSource) return 0;
    if (!this.gainMatchEnabled) return 1.0;
    if (kind === 'master') return dbToLin(this.abGains.master_db);
    if (kind === 'target') return dbToLin(this.abGains.target_db);
    return dbToLin(this.abGains.reference_db);
  }

  private updateGainRouting(): void {
    if (!this.ctx) return;
    const now = this.ctx.currentTime;
    for (const k of ['master', 'target', 'reference'] as ABSource[]) {
      const g = this.gains[k];
      if (!g) continue;
      const target = this.targetGainFor(k);
      g.gain.cancelScheduledValues(now);
      g.gain.setValueAtTime(g.gain.value, now);
      g.gain.linearRampToValueAtTime(target, now + 0.022);
    }
  }

  private stopNodes(): void {
    for (const k of ['master', 'target', 'reference'] as ABSource[]) {
      const node = this.sources[k];
      if (node) {
        try {
          node.stop();
          node.disconnect();
        } catch {
          // ignore
        }
        this.sources[k] = null;
      }
    }
  }

  play(fromSec?: number): void {
    const dur = this.getDuration();
    if (dur <= 0) return;

    const ctx = this.ensureContext();
    if (ctx.state === 'suspended') {
      void ctx.resume();
    }

    this.stopNodes();

    let offset = fromSec !== undefined ? fromSec : this.offsetSec;
    if (offset >= dur - 0.05) offset = 0;
    offset = Math.max(0, offset);

    const useLoop = this.loopEnabled && this.loopEnd > this.loopStart + 0.25 && this.loopEnd <= dur + 0.05;
    if (useLoop && (offset < this.loopStart || offset >= this.loopEnd)) {
      offset = this.loopStart;
    }

    const startAt = ctx.currentTime + 0.015;
    for (const k of ['master', 'target', 'reference'] as ABSource[]) {
      const buf = this.buffers[k];
      const gainNode = this.gains[k];
      if (!buf || !gainNode) continue;

      const src = ctx.createBufferSource();
      src.buffer = buf;
      src.connect(gainNode);

      if (useLoop && k !== 'reference') {
        src.loop = true;
        src.loopStart = Math.min(this.loopStart, buf.duration - 0.1);
        src.loopEnd = Math.min(this.loopEnd, buf.duration);
        src.start(startAt, Math.min(offset, buf.duration - 0.05));
      } else if (k === 'reference') {
        src.loop = true;
        const refOffset = buf.duration > 0.2 ? offset % buf.duration : 0;
        src.start(startAt, refOffset);
      } else {
        src.start(startAt, Math.min(offset, buf.duration - 0.05));
      }
      this.sources[k] = src;
    }

    this.offsetSec = offset;
    this.startCtxTime = startAt;
    this.isPlaying = true;
    this.updateGainRouting();
  }

  pause(): void {
    if (!this.isPlaying) return;
    this.offsetSec = this.getCurrentTime();
    this.stopNodes();
    this.isPlaying = false;
  }

  seek(sec: number): void {
    const dur = this.getDuration();
    const clamped = Math.max(0, Math.min(sec, Math.max(0, dur - 0.05)));
    if (this.isPlaying) {
      this.play(clamped);
    } else {
      this.offsetSec = clamped;
    }
  }

  getLiveMeters(): LiveMeterSnapshot {
    if (!this.isPlaying || !this.analyserL || !this.analyserR) {
      return { peakL: 0, peakR: 0, rmsL: 0, rmsR: 0, correlation: 1 };
    }
    this.analyserL.getFloatTimeDomainData(this.bufL);
    this.analyserR.getFloatTimeDomainData(this.bufR);

    let pkL = 0;
    let pkR = 0;
    let sumL2 = 0;
    let sumR2 = 0;
    let sumLR = 0;
    const n = this.bufL.length;
    for (let i = 0; i < n; i++) {
      const l = this.bufL[i];
      const r = this.bufR[i];
      const al = Math.abs(l);
      const ar = Math.abs(r);
      if (al > pkL) pkL = al;
      if (ar > pkR) pkR = ar;
      sumL2 += l * l;
      sumR2 += r * r;
      sumLR += l * r;
    }
    const denom = Math.sqrt(sumL2 * sumR2) + 1e-12;
    const corr = Math.max(-1, Math.min(1, sumLR / denom));
    return {
      peakL: Math.min(1, pkL),
      peakR: Math.min(1, pkR),
      rmsL: Math.min(1, Math.sqrt(sumL2 / n)),
      rmsR: Math.min(1, Math.sqrt(sumR2 / n)),
      correlation: corr,
    };
  }

  dispose(): void {
    this.stopNodes();
    if (this.ctx) {
      void this.ctx.close();
      this.ctx = null;
    }
  }
}
