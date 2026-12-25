import React from 'react';
import type { StemName, StemStrip } from '../types';
import { BipolarSlider, SliderControl } from './ConsoleControls';
import { FolderTrayGlyph } from './ConsoleIcons';

interface StemMixerProps {
  stemsLoaded: Record<StemName, string | null>;
  strips: Record<StemName, StemStrip>;
  hasTargetTrack: boolean;
  balanceNotes: string[];
  busy: boolean;
  onUploadStem: (stem: StemName) => void;
  onSplitStems: () => void;
  onAutoBalance: () => void;
  onChangeStrip: (stem: StemName, strip: StemStrip) => void;
  onApplyMix: () => void;
}

const STEM_CHANNELS: { key: StemName; label: string }[] = [
  { key: 'vocals', label: 'Vocals' },
  { key: 'drums', label: 'Drums' },
  { key: 'bass', label: 'Bass' },
  { key: 'other', label: 'Other' },
];

export const StemMixer: React.FC<StemMixerProps> = ({
  stemsLoaded,
  strips,
  hasTargetTrack,
  balanceNotes,
  busy,
  onUploadStem,
  onSplitStems,
  onAutoBalance,
  onChangeStrip,
  onApplyMix,
}) => {
  const anyStemLoaded = Object.values(stemsLoaded).some(Boolean);

  return (
    <section
      aria-labelledby="stem-mixer-heading"
      className="bg-studio-surface flex-1 flex flex-col min-h-0"
    >
      {/* Toolbar */}
      <div className="px-4 py-2.5 border-b border-studio-rule flex items-center justify-between flex-wrap gap-2">
        <h2 id="stem-mixer-heading" className="text-xs font-semibold text-ink-primary">
          Stem Mixer
        </h2>

        <div className="flex items-center gap-2 flex-wrap">
          <button
            type="button"
            onClick={onSplitStems}
            disabled={!hasTargetTrack || busy}
            title="Separate the loaded stereo track into 4 lossless-sum stems"
            className="min-h-[44px] lg:min-h-[28px] px-2.5 rounded bg-studio-raised hover:bg-[#30302C] border border-studio-border text-xs text-ink-primary disabled:opacity-40 transition-colors duration-100"
          >
            Split Stereo Track
          </button>

          <button
            type="button"
            onClick={onAutoBalance}
            disabled={!anyStemLoaded || busy}
            className="min-h-[44px] lg:min-h-[28px] px-2.5 rounded bg-studio-raised hover:bg-[#30302C] border border-accent-steel text-xs text-accent-steel disabled:opacity-40 transition-colors duration-100"
          >
            Auto-Balance
          </button>

          <button
            type="button"
            onClick={onApplyMix}
            disabled={!anyStemLoaded || busy}
            className="min-h-[44px] lg:min-h-[28px] px-3 rounded bg-accent-amber hover:bg-accent-amberHover text-studio-canvas text-xs font-semibold disabled:opacity-40 transition-colors duration-100"
          >
            {busy ? 'Rendering...' : 'Apply Mix & Master'}
          </button>
        </div>
      </div>

      {/* Actionable Empty State (R-27) */}
      {!anyStemLoaded && (
        <div className="px-4 py-2.5 bg-studio-canvas border-b border-studio-rule text-xs text-ink-secondary">
          No stems loaded yet. Load individual stem files below, or open a stereo track above and choose Split Stereo Track.
        </div>
      )}

      {/* 4 Clean Horizontal Stem Rows */}
      <div className="flex-1 divide-y divide-studio-rule overflow-y-auto">
        {STEM_CHANNELS.map(({ key, label }) => {
          const strip = strips[key];
          const loadedName = stemsLoaded[key];
          const panDisplay =
            Math.abs(strip.pan) < 0.03
              ? 'C'
              : strip.pan < 0
              ? `L${Math.round(-strip.pan * 100)}`
              : `R${Math.round(strip.pan * 100)}`;

          return (
            <div key={key} className="px-4 py-3.5 flex flex-col gap-3">
              {/* Row Header */}
              <div className="flex items-center justify-between gap-3 flex-wrap">
                <div className="flex items-baseline gap-2.5 min-w-0">
                  <span className="text-xs font-semibold text-ink-primary">{label}</span>
                  <span className="text-xs text-ink-muted truncate" title={loadedName ?? 'No file loaded'}>
                    {loadedName ?? 'No file loaded'}
                  </span>
                </div>

                <div className="flex items-center gap-1.5">
                  <button
                    type="button"
                    aria-pressed={strip.mute}
                    onClick={() => onChangeStrip(key, { ...strip, mute: !strip.mute })}
                    className={`min-h-[44px] lg:min-h-[26px] px-2.5 rounded text-xs font-medium border transition-colors duration-100 ${
                      strip.mute
                        ? 'bg-signal-clipBg border-signal-clip text-signal-clipInk'
                        : 'bg-studio-canvas border-studio-rule text-ink-secondary hover:border-studio-border hover:text-ink-primary'
                    }`}
                  >
                    Mute
                  </button>
                  <button
                    type="button"
                    aria-pressed={strip.solo}
                    onClick={() => onChangeStrip(key, { ...strip, solo: !strip.solo })}
                    className={`min-h-[44px] lg:min-h-[26px] px-2.5 rounded text-xs font-medium border transition-colors duration-100 ${
                      strip.solo
                        ? 'bg-accent-amber border-accent-amber text-studio-canvas font-semibold'
                        : 'bg-studio-canvas border-studio-rule text-ink-secondary hover:border-studio-border hover:text-ink-primary'
                    }`}
                  >
                    Solo
                  </button>
                  <button
                    type="button"
                    onClick={() => onUploadStem(key)}
                    aria-label={`Load ${label} stem file`}
                    className="min-h-[44px] lg:min-h-[26px] px-2.5 rounded bg-studio-raised hover:bg-[#30302C] border border-studio-border text-xs text-ink-primary inline-flex items-center gap-1.5 transition-colors duration-100"
                  >
                    <FolderTrayGlyph className="w-3.5 h-3.5 text-ink-secondary" />
                    Load
                  </button>
                </div>
              </div>

              {/* Clean Linear Controls Grid */}
              <div className="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-6 gap-x-4 gap-y-2.5">
                <BipolarSlider
                  id={`stem-${key}-gain`}
                  label="Gain"
                  value={strip.gain_db}
                  min={-24}
                  max={12}
                  step={0.5}
                  defaultValue={0}
                  display={`${strip.gain_db >= 0 ? '+' : ''}${strip.gain_db.toFixed(1)} dB`}
                  onChange={(v) => onChangeStrip(key, { ...strip, gain_db: v })}
                />
                <BipolarSlider
                  id={`stem-${key}-pan`}
                  label="Pan"
                  value={strip.pan}
                  min={-1}
                  max={1}
                  step={0.05}
                  defaultValue={0}
                  positiveTone="steel"
                  negativeTone="steel"
                  display={panDisplay}
                  onChange={(v) => onChangeStrip(key, { ...strip, pan: v })}
                />
                <BipolarSlider
                  id={`stem-${key}-low`}
                  label="Low"
                  value={strip.low_db}
                  min={-9}
                  max={9}
                  step={0.5}
                  defaultValue={0}
                  positiveTone="neutral"
                  negativeTone="neutral"
                  display={`${strip.low_db >= 0 ? '+' : ''}${strip.low_db.toFixed(1)}`}
                  onChange={(v) => onChangeStrip(key, { ...strip, low_db: v })}
                />
                <BipolarSlider
                  id={`stem-${key}-mid`}
                  label="Mid"
                  value={strip.mid_db}
                  min={-9}
                  max={9}
                  step={0.5}
                  defaultValue={0}
                  positiveTone="neutral"
                  negativeTone="neutral"
                  display={`${strip.mid_db >= 0 ? '+' : ''}${strip.mid_db.toFixed(1)}`}
                  onChange={(v) => onChangeStrip(key, { ...strip, mid_db: v })}
                />
                <BipolarSlider
                  id={`stem-${key}-high`}
                  label="High"
                  value={strip.high_db}
                  min={-9}
                  max={9}
                  step={0.5}
                  defaultValue={0}
                  positiveTone="neutral"
                  negativeTone="neutral"
                  display={`${strip.high_db >= 0 ? '+' : ''}${strip.high_db.toFixed(1)}`}
                  onChange={(v) => onChangeStrip(key, { ...strip, high_db: v })}
                />
                <SliderControl
                  id={`stem-${key}-comp`}
                  label="Comp"
                  value={strip.comp}
                  min={0}
                  max={1}
                  step={0.05}
                  defaultValue={0}
                  tone="neutral"
                  display={`${Math.round(strip.comp * 100)}%`}
                  onChange={(v) => onChangeStrip(key, { ...strip, comp: v })}
                />
              </div>
            </div>
          );
        })}
      </div>

      {/* Balance Notes */}
      {balanceNotes.length > 0 && (
        <div className="bg-studio-canvas border-t border-studio-rule px-4 py-2 text-xs text-ink-secondary flex flex-wrap gap-x-5 gap-y-1">
          {balanceNotes.map((n, i) => (
            <span key={i}>{n}</span>
          ))}
        </div>
      )}
    </section>
  );
};
