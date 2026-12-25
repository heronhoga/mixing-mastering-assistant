import React, { useCallback, useEffect, useRef, useState } from 'react';
import type { ABGains, ABSource } from '../types';
import type { ABPlayer, LiveMeterSnapshot } from '../audio/abPlayer';
import { LoopGlyph, PauseGlyph, PlayGlyph, ReturnStartGlyph, SpeakerGlyph } from './ConsoleIcons';

interface TransportBarProps {
  player: ABPlayer;
  waveform: number[];
  durationSec: number;
  activeSource: ABSource;
  onChangeSource: (src: ABSource) => void;
  hasMaster: boolean;
  hasTarget: boolean;
  hasReference: boolean;
  gainMatch: boolean;
  onToggleGainMatch: () => void;
  abGains: ABGains;
  onLiveMeters: (snapshot: LiveMeterSnapshot, playing: boolean) => void;
}

const ZERO_METERS: LiveMeterSnapshot = {
  peakL: 0,
  peakR: 0,
  rmsL: 0,
  rmsR: 0,
  correlation: 1,
};

function fmtTime(sec: number): string {
  const s = Math.max(0, sec);
  const m = Math.floor(s / 60);
  const r = s % 60;
  return `${String(m).padStart(2, '0')}:${r < 10 ? '0' : ''}${r.toFixed(1)}`;
}

export const TransportBar: React.FC<TransportBarProps> = ({
  player,
  waveform,
  durationSec,
  activeSource,
  onChangeSource,
  hasMaster,
  hasTarget,
  hasReference,
  gainMatch,
  onToggleGainMatch,
  abGains,
  onLiveMeters,
}) => {
  const [isPlaying, setIsPlaying] = useState(false);
  const [currentTime, setCurrentTime] = useState(0);
  const [volume, setVolume] = useState(0.9);
  const [loopEnabled, setLoopEnabled] = useState(false);
  const [loopRange, setLoopRange] = useState<[number, number]>([0, 0]);

  const dragStartRef = useRef<number | null>(null);
  const waveRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    if (!isPlaying) {
      onLiveMeters(ZERO_METERS, false);
      return;
    }
    let raf = 0;
    const tick = () => {
      const playing = player.getIsPlaying();
      setCurrentTime(player.getCurrentTime());
      if (!playing) {
        setIsPlaying(false);
        onLiveMeters(ZERO_METERS, false);
        return;
      }
      onLiveMeters(player.getLiveMeters(), true);
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [isPlaying, player, onLiveMeters]);

  const togglePlay = useCallback(() => {
    if (!hasTarget && !hasMaster) return;
    if (player.getIsPlaying()) {
      player.pause();
      setIsPlaying(false);
      setCurrentTime(player.getCurrentTime());
    } else {
      player.play();
      setIsPlaying(player.getIsPlaying());
    }
  }, [hasMaster, hasTarget, player]);

  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const el = e.target as HTMLElement | null;
      const tag = el?.tagName;
      const role = el?.getAttribute('role');
      if (['INPUT', 'TEXTAREA', 'SELECT', 'BUTTON'].includes(tag ?? '') || role === 'slider') return;
      if (e.code === 'Space') {
        e.preventDefault();
        togglePlay();
      } else if (e.key === '1' && hasMaster) {
        onChangeSource('master');
      } else if (e.key === '2' && hasTarget) {
        onChangeSource('target');
      } else if (e.key === '3' && hasReference) {
        onChangeSource('reference');
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [togglePlay, hasMaster, hasTarget, hasReference, onChangeSource]);

  const handleRestart = () => {
    const nextTime = loopEnabled && loopRange[1] > loopRange[0] ? loopRange[0] : 0;
    player.seek(nextTime);
    setCurrentTime(nextTime);
  };

  const toggleLoop = () => {
    if (!durationSec) return;
    const next = !loopEnabled;
    let [ls, le] = loopRange;
    if (next && le <= ls + 0.5) {
      ls = Math.max(0, durationSec * 0.35);
      le = Math.min(durationSec, ls + Math.min(12, durationSec * 0.3));
      setLoopRange([ls, le]);
    }
    setLoopEnabled(next);
    player.setLoop(next, ls, le);
  };

  const seekTo = (t: number) => {
    if (!durationSec) return;
    const clamped = Math.max(0, Math.min(durationSec, t));
    player.seek(clamped);
    setCurrentTime(clamped);
  };

  const ratioFromPointer = (clientX: number): number => {
    const rect = waveRef.current?.getBoundingClientRect();
    if (!rect || rect.width <= 0) return 0;
    return Math.max(0, Math.min(1, (clientX - rect.left) / rect.width));
  };

  const onWavePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!durationSec) return;
    const t = ratioFromPointer(e.clientX) * durationSec;
    dragStartRef.current = t;
    seekTo(t);
  };

  const onWavePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (dragStartRef.current === null || !durationSec) return;
    const t = ratioFromPointer(e.clientX) * durationSec;
    if (Math.abs(t - dragStartRef.current) > 0.3) {
      const s = Math.min(dragStartRef.current, t);
      const end = Math.max(dragStartRef.current, t);
      setLoopRange([s, end]);
      setLoopEnabled(true);
      player.setLoop(true, s, end);
    }
  };

  const onWavePointerUp = () => {
    dragStartRef.current = null;
  };

  const onWaveKeyDown = (e: React.KeyboardEvent<HTMLDivElement>) => {
    if (!durationSec) return;
    const step = e.shiftKey ? 1 : 5;
    if (e.key === 'ArrowRight') {
      e.preventDefault();
      seekTo(currentTime + step);
    } else if (e.key === 'ArrowLeft') {
      e.preventDefault();
      seekTo(currentTime - step);
    } else if (e.key === 'Home') {
      e.preventDefault();
      seekTo(0);
    } else if (e.key === 'End') {
      e.preventDefault();
      seekTo(Math.max(0, durationSec - 0.1));
    }
  };

  const progressPct = durationSec > 0 ? Math.min(100, (currentTime / durationSec) * 100) : 0;
  const activeGainHint =
    activeSource === 'target'
      ? abGains.target_db
      : activeSource === 'reference'
      ? abGains.reference_db
      : abGains.master_db;

  return (
    <footer
      aria-label="Playback transport and waveform"
      className="shrink-0 bg-studio-surface border-t border-studio-rule flex flex-col"
    >
      {/* Flat Waveform Scrubber */}
      <div
        ref={waveRef}
        role="slider"
        tabIndex={durationSec > 0 ? 0 : -1}
        aria-label="Playback position"
        aria-valuemin={0}
        aria-valuemax={Number(durationSec.toFixed(1))}
        aria-valuenow={Number(currentTime.toFixed(1))}
        aria-valuetext={`${fmtTime(currentTime)} of ${fmtTime(durationSec)}`}
        aria-disabled={durationSec <= 0}
        onPointerDown={onWavePointerDown}
        onPointerMove={onWavePointerMove}
        onPointerUp={onWavePointerUp}
        onPointerLeave={onWavePointerUp}
        onKeyDown={onWaveKeyDown}
        className={`relative h-10 bg-studio-plot border-b border-studio-rule overflow-hidden select-none flex items-center px-3 ${
          durationSec > 0 ? 'cursor-pointer' : 'cursor-default'
        }`}
        title={
          durationSec > 0
            ? 'Click to seek, drag across a section to loop, or use arrow keys'
            : 'Open an audio file above first'
        }
      >
        {loopEnabled && durationSec > 0 && loopRange[1] > loopRange[0] && (
          <div
            className="absolute top-0 bottom-0 bg-accent-amber/15 border-x border-accent-amber pointer-events-none"
            style={{
              left: `${(loopRange[0] / durationSec) * 100}%`,
              width: `${((loopRange[1] - loopRange[0]) / durationSec) * 100}%`,
            }}
          />
        )}

        <div className="w-full h-full flex items-center gap-[1px]">
          {waveform.length > 0 ? (
            waveform.map((pk, idx) => {
              const barPct = (idx / waveform.length) * 100;
              const passed = barPct <= progressPct;
              const hPct = Math.max(8, Math.min(88, pk * 86));
              const barColor =
                activeSource === 'master'
                  ? passed
                    ? 'bg-accent-amber'
                    : 'bg-[#543E1F]'
                  : activeSource === 'reference'
                  ? passed
                    ? 'bg-accent-steel'
                    : 'bg-[#2E404A]'
                  : passed
                  ? 'bg-ink-primary'
                  : 'bg-[#403F3B]';
              return (
                <div
                  key={idx}
                  className={`flex-1 rounded-[1px] ${barColor}`}
                  style={{ height: `${hPct}%` }}
                />
              );
            })
          ) : (
            <div className="w-full text-center text-xs text-ink-muted px-2">
              Open a track above to view its waveform and audition A/B playback.
            </div>
          )}
        </div>

        {durationSec > 0 && (
          <div
            aria-hidden="true"
            className="absolute top-0 bottom-0 w-[2px] bg-ink-primary pointer-events-none"
            style={{ left: `${progressPct}%` }}
          />
        )}
      </div>

      {/* Transport Controls */}
      <div className="px-4 py-2 flex flex-col lg:flex-row lg:items-center lg:justify-between gap-2.5">
        <div className="flex items-center gap-2 flex-wrap">
          <button
            type="button"
            onClick={togglePlay}
            disabled={!hasTarget && !hasMaster}
            aria-label={isPlaying ? 'Pause playback' : 'Start playback'}
            title="Play or pause (Space)"
            className="min-h-[44px] min-w-[44px] lg:min-h-[32px] lg:min-w-[36px] px-2.5 rounded bg-accent-amber hover:bg-accent-amberHover active:bg-ink-primary disabled:bg-studio-raised disabled:text-ink-muted text-studio-canvas flex items-center justify-center transition-colors duration-100"
          >
            {isPlaying ? <PauseGlyph className="w-4 h-4" /> : <PlayGlyph className="w-4 h-4" />}
          </button>

          <button
            type="button"
            onClick={handleRestart}
            disabled={!hasTarget && !hasMaster}
            aria-label="Return to start"
            title="Return to start"
            className="min-h-[44px] min-w-[44px] lg:min-h-[32px] lg:min-w-[34px] rounded bg-studio-raised hover:bg-[#30302C] border border-studio-border text-ink-primary flex items-center justify-center transition-colors duration-100 disabled:opacity-45"
          >
            <ReturnStartGlyph className="w-3.5 h-3.5" />
          </button>

          <button
            type="button"
            onClick={toggleLoop}
            disabled={!durationSec}
            aria-pressed={loopEnabled}
            title="Toggle section loop (or drag on waveform)"
            className={`min-h-[44px] lg:min-h-[32px] px-3 rounded border text-xs font-medium flex items-center gap-1.5 transition-colors duration-100 disabled:opacity-45 ${
              loopEnabled
                ? 'bg-studio-raised border-accent-amber text-accent-amber'
                : 'bg-studio-raised border-studio-border text-ink-secondary hover:text-ink-primary hover:bg-[#30302C]'
            }`}
          >
            <LoopGlyph className="w-3.5 h-3.5" />
            Loop
          </button>

          <span
            aria-label="Playback time"
            className="font-mono tabular-nums text-xs text-ink-primary px-2 min-w-[116px]"
          >
            {fmtTime(currentTime)} <span className="text-ink-muted">/</span> {fmtTime(durationSec)}
          </span>
        </div>

        {/* Source Switcher + Gain Match */}
        <div className="flex items-center gap-2 flex-wrap">
          <div
            role="group"
            aria-label="Audition source"
            className="flex items-center bg-studio-canvas p-0.5 rounded border border-studio-rule gap-0.5"
          >
            <button
              type="button"
              onClick={() => onChangeSource('master')}
              disabled={!hasMaster}
              aria-pressed={activeSource === 'master'}
              title="Listen to Mastered Output (Shortcut: 1)"
              className={`min-h-[44px] lg:min-h-[28px] px-3 rounded-[3px] text-xs font-medium transition-colors duration-100 disabled:opacity-40 ${
                activeSource === 'master'
                  ? 'bg-accent-amber text-studio-canvas font-semibold'
                  : 'text-ink-secondary hover:text-ink-primary hover:bg-studio-raised'
              }`}
            >
              Master
            </button>
            <button
              type="button"
              onClick={() => onChangeSource('target')}
              disabled={!hasTarget}
              aria-pressed={activeSource === 'target'}
              title="Listen to Original Track (Shortcut: 2)"
              className={`min-h-[44px] lg:min-h-[28px] px-3 rounded-[3px] text-xs font-medium transition-colors duration-100 disabled:opacity-40 ${
                activeSource === 'target'
                  ? 'bg-ink-primary text-studio-canvas font-semibold'
                  : 'text-ink-secondary hover:text-ink-primary hover:bg-studio-raised'
              }`}
            >
              Original
            </button>
            <button
              type="button"
              onClick={() => onChangeSource('reference')}
              disabled={!hasReference}
              aria-pressed={activeSource === 'reference'}
              title="Listen to Reference Track (Shortcut: 3)"
              className={`min-h-[44px] lg:min-h-[28px] px-3 rounded-[3px] text-xs font-medium transition-colors duration-100 disabled:opacity-40 ${
                activeSource === 'reference'
                  ? 'bg-accent-steel text-studio-canvas font-semibold'
                  : 'text-ink-secondary hover:text-ink-primary hover:bg-studio-raised'
              }`}
            >
              Reference
            </button>
          </div>

          <button
            type="button"
            onClick={onToggleGainMatch}
            aria-pressed={gainMatch}
            title="Match Original and Reference playback loudness to Master LUFS"
            className={`min-h-[44px] lg:min-h-[32px] px-3 rounded border text-xs font-medium transition-colors duration-100 ${
              gainMatch
                ? 'bg-studio-raised border-studio-borderRaised text-ink-primary'
                : 'bg-studio-canvas border-studio-rule text-ink-muted hover:text-ink-secondary'
            }`}
          >
            Gain Match: {gainMatch ? 'On' : 'Off'}
            {gainMatch && Math.abs(activeGainHint) >= 0.1 && (
              <span className="font-mono tabular-nums text-ink-secondary ml-1.5">
                ({activeGainHint > 0 ? '+' : ''}
                {activeGainHint.toFixed(1)} dB)
              </span>
            )}
          </button>
        </div>

        {/* Monitor Volume */}
        <div className="flex items-center gap-2.5">
          <label htmlFor="monitor-volume" className="text-ink-secondary flex items-center shrink-0">
            <SpeakerGlyph className="w-4 h-4" />
            <span className="sr-only">Monitor volume</span>
          </label>
          <input
            id="monitor-volume"
            type="range"
            min={0}
            max={1}
            step={0.01}
            value={volume}
            aria-valuetext={`${Math.round(volume * 100)}%`}
            onChange={(e) => {
              const v = Number(e.target.value);
              setVolume(v);
              player.setVolume(v);
            }}
            className="studio-slider studio-slider-neutral w-28"
          />
          <span className="font-mono tabular-nums text-xs text-ink-muted w-9 text-right">
            {Math.round(volume * 100)}%
          </span>
        </div>
      </div>
    </footer>
  );
};
