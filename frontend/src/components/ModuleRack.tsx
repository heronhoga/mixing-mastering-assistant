import React, { useRef, useState } from 'react';
import type { BandName, MasteringParams } from '../types';
import { BipolarSlider, SliderControl } from './ConsoleControls';

interface ModuleRackProps {
  params: MasteringParams;
  onChange: (next: MasteringParams) => void;
  onApply: (next: MasteringParams) => void;
  onResetToAssistant: () => void;
  hasAssistantBaseline: boolean;
  canRender: boolean;
  isProcessing: boolean;
  refLufs?: number;
  dirty: boolean;
}

type ModuleKey = 'match_eq' | 'dynamics' | 'imager' | 'exciter' | 'maximizer';

const MODULES: { key: ModuleKey; title: string }[] = [
  { key: 'match_eq', title: 'Match EQ' },
  { key: 'dynamics', title: 'Dynamics' },
  { key: 'imager', title: 'Imager' },
  { key: 'exciter', title: 'Exciter' },
  { key: 'maximizer', title: 'Maximizer' },
];

const BAND_META: { key: BandName; label: string; freq: string }[] = [
  { key: 'low', label: 'Sub / Bass', freq: '<120 Hz' },
  { key: 'low_mid', label: 'Low-Mid', freq: '320 Hz' },
  { key: 'high_mid', label: 'High-Mid', freq: '1.8 kHz' },
  { key: 'high', label: 'High / Air', freq: '>4.5 kHz' },
];

export const ModuleRack: React.FC<ModuleRackProps> = ({
  params,
  onChange,
  onApply,
  onResetToAssistant,
  hasAssistantBaseline,
  canRender,
  isProcessing,
  refLufs,
  dirty,
}) => {
  const [activeTab, setActiveTab] = useState<ModuleKey>('match_eq');
  const tabRefs = useRef<(HTMLButtonElement | null)[]>([]);

  const toggleModule = (key: ModuleKey) => {
    const next: MasteringParams = {
      ...params,
      [key]: { ...params[key], enabled: !params[key].enabled },
    };
    onChange(next);
    if (canRender) {
      onApply(next);
    }
  };

  const update = (patch: Partial<MasteringParams>) => {
    onChange({ ...params, ...patch });
  };

  const onTabKeyDown = (e: React.KeyboardEvent<HTMLButtonElement>, idx: number) => {
    let nextIdx: number | null = null;
    if (e.key === 'ArrowRight') nextIdx = (idx + 1) % MODULES.length;
    else if (e.key === 'ArrowLeft') nextIdx = (idx - 1 + MODULES.length) % MODULES.length;
    else if (e.key === 'Home') nextIdx = 0;
    else if (e.key === 'End') nextIdx = MODULES.length - 1;
    if (nextIdx !== null) {
      e.preventDefault();
      setActiveTab(MODULES[nextIdx].key);
      tabRefs.current[nextIdx]?.focus();
    }
  };

  const activeModule = MODULES.find((m) => m.key === activeTab)!;
  const activeEnabled = params[activeTab].enabled;

  return (
    <section
      aria-labelledby="signal-chain-heading"
      className="bg-studio-surface flex-1 flex flex-col min-h-0"
    >
      {/* Clean Tab Bar & Apply Controls */}
      <div className="px-4 border-b border-studio-rule flex items-center justify-between gap-3 flex-wrap">
        <div
          role="tablist"
          aria-label="Mastering modules"
          className="flex items-center flex-wrap gap-1"
        >
          <h2 id="signal-chain-heading" className="sr-only">
            Mastering Chain
          </h2>
          {MODULES.map((m, idx) => {
            const enabled = params[m.key].enabled;
            const selected = activeTab === m.key;
            return (
              <button
                key={m.key}
                ref={(el) => {
                  tabRefs.current[idx] = el;
                }}
                type="button"
                role="tab"
                id={`module-tab-${m.key}`}
                aria-selected={selected}
                aria-controls={`module-panel-${m.key}`}
                tabIndex={selected ? 0 : -1}
                onClick={() => setActiveTab(m.key)}
                onKeyDown={(e) => onTabKeyDown(e, idx)}
                className={`relative min-h-[44px] lg:min-h-[40px] px-3 text-xs font-medium whitespace-nowrap transition-colors duration-100 ${
                  selected
                    ? 'text-ink-primary'
                    : 'text-ink-muted hover:text-ink-secondary'
                } ${!enabled ? 'line-through' : ''}`}
              >
                {m.title}
                {selected && (
                  <span
                    aria-hidden="true"
                    className="absolute left-2 right-2 bottom-0 h-[2px] bg-accent-amber"
                  />
                )}
              </button>
            );
          })}
        </div>

        <div className="flex items-center gap-2 py-2 flex-wrap">
          <button
            type="button"
            role="switch"
            aria-checked={activeEnabled}
            onClick={() => toggleModule(activeTab)}
            className={`min-h-[44px] lg:min-h-[28px] px-2.5 rounded border text-xs font-medium transition-colors duration-100 ${
              activeEnabled
                ? 'bg-studio-raised border-studio-border text-ink-primary hover:bg-[#30302C]'
                : 'bg-studio-canvas border-studio-rule text-ink-muted hover:text-ink-secondary'
            }`}
          >
            {activeEnabled ? `${activeModule.title}: On` : `${activeModule.title}: Bypassed`}
          </button>

          {hasAssistantBaseline && (
            <button
              type="button"
              onClick={onResetToAssistant}
              disabled={isProcessing || !canRender}
              className="min-h-[44px] lg:min-h-[28px] px-2.5 rounded bg-studio-raised hover:bg-[#30302C] border border-studio-border text-xs text-ink-secondary hover:text-ink-primary disabled:opacity-40 transition-colors duration-100"
            >
              Reset
            </button>
          )}

          <button
            type="button"
            onClick={() => onApply(params)}
            disabled={isProcessing || !canRender}
            title={canRender ? 'Render audio with current settings' : 'Load an audio track first'}
            className={`min-h-[44px] lg:min-h-[28px] px-3 rounded text-xs font-semibold transition-colors duration-100 disabled:opacity-40 ${
              dirty && canRender
                ? 'bg-accent-amber hover:bg-accent-amberHover text-studio-canvas'
                : 'bg-studio-raised hover:bg-[#30302C] border border-studio-border text-ink-primary'
            }`}
          >
            {isProcessing ? 'Rendering...' : dirty ? 'Apply Changes' : 'Re-Render'}
          </button>
        </div>
      </div>

      {/* Active Module Panel */}
      <div
        role="tabpanel"
        id={`module-panel-${activeTab}`}
        aria-labelledby={`module-tab-${activeTab}`}
        className="flex-1 p-5 bg-studio-surface overflow-y-auto"
      >
        {/* MATCH EQ */}
        {activeTab === 'match_eq' && (
          <div className="grid grid-cols-1 md:grid-cols-2 gap-6 md:gap-8">
            <div className="flex flex-col gap-4">
              <div className="flex items-center justify-between gap-2">
                <h3 className="text-xs font-semibold text-ink-primary">Curve Matching</h3>
                <div
                  role="group"
                  aria-label="Filter phase mode"
                  className="flex bg-studio-canvas rounded p-0.5 border border-studio-rule gap-0.5"
                >
                  {(['minimum', 'linear'] as const).map((m) => (
                    <button
                      key={m}
                      type="button"
                      aria-pressed={params.match_eq.phase_mode === m}
                      onClick={() => update({ match_eq: { ...params.match_eq, phase_mode: m } })}
                      className={`min-h-[44px] lg:min-h-[26px] px-2.5 rounded-[3px] text-xs capitalize transition-colors duration-100 ${
                        params.match_eq.phase_mode === m
                          ? 'bg-studio-raised text-ink-primary font-medium'
                          : 'text-ink-muted hover:text-ink-secondary'
                      }`}
                    >
                      {m} Phase
                    </button>
                  ))}
                </div>
              </div>

              <SliderControl
                id="eq-amount"
                label="Match Amount"
                value={params.match_eq.amount}
                min={0}
                max={1.2}
                step={0.01}
                defaultValue={0.75}
                display={`${Math.round(params.match_eq.amount * 100)}%`}
                onChange={(v) => update({ match_eq: { ...params.match_eq, amount: v } })}
              />

              <SliderControl
                id="eq-smoothing"
                label="Smoothing"
                value={params.match_eq.smoothing}
                min={0.2}
                max={4.0}
                step={0.1}
                defaultValue={1.2}
                tone="neutral"
                display={params.match_eq.smoothing.toFixed(1)}
                onChange={(v) => update({ match_eq: { ...params.match_eq, smoothing: v } })}
              />

              <SliderControl
                id="eq-hpf"
                label="Low Cut Filter"
                value={params.match_eq.low_cut_hz}
                min={0}
                max={80}
                step={1}
                defaultValue={28}
                tone="neutral"
                display={
                  params.match_eq.low_cut_hz < 15 ? 'Off' : `${Math.round(params.match_eq.low_cut_hz)} Hz`
                }
                onChange={(v) => update({ match_eq: { ...params.match_eq, low_cut_hz: v } })}
              />
            </div>

            <div className="flex flex-col gap-3.5 md:border-l md:border-studio-rule md:pl-8">
              <div className="flex items-baseline justify-between">
                <h3 className="text-xs font-semibold text-ink-primary">4-Band Trim</h3>
                <span className="text-xs text-ink-muted">Double-click to zero</span>
              </div>

              {(
                [
                  { id: 'eq-trim-low', field: 'low_trim_db', label: 'Sub / Bass', sub: '<120 Hz' },
                  { id: 'eq-trim-lm', field: 'low_mid_trim_db', label: 'Low-Mid', sub: '320 Hz' },
                  { id: 'eq-trim-hm', field: 'high_mid_trim_db', label: 'High-Mid', sub: '1.8 kHz' },
                  { id: 'eq-trim-hi', field: 'high_trim_db', label: 'High / Air', sub: '>4.5 kHz' },
                ] as const
              ).map((item) => {
                const val = params.match_eq[item.field];
                return (
                  <BipolarSlider
                    key={item.field}
                    id={item.id}
                    label={item.label}
                    sublabel={item.sub}
                    value={val}
                    min={-6}
                    max={6}
                    step={0.1}
                    defaultValue={0}
                    display={`${val >= 0 ? '+' : ''}${val.toFixed(1)} dB`}
                    onChange={(v) => update({ match_eq: { ...params.match_eq, [item.field]: v } })}
                  />
                );
              })}
            </div>
          </div>
        )}

        {/* DYNAMICS */}
        {activeTab === 'dynamics' && (
          <div className="grid grid-cols-1 md:grid-cols-2 gap-6 md:gap-8">
            <div className="flex flex-col gap-4">
              <h3 className="text-xs font-semibold text-ink-primary">Multiband Compression</h3>

              <SliderControl
                id="dyn-amount"
                label="Parallel Mix"
                value={params.dynamics.amount}
                min={0}
                max={1}
                step={0.01}
                defaultValue={0.35}
                display={`${Math.round(params.dynamics.amount * 100)}%`}
                onChange={(v) => update({ dynamics: { ...params.dynamics, amount: v } })}
              />

              <SliderControl
                id="dyn-punch"
                label="Transient Punch"
                value={params.dynamics.punch}
                min={0}
                max={1}
                step={0.01}
                defaultValue={0.55}
                tone="neutral"
                display={`${Math.round(params.dynamics.punch * 100)}%`}
                onChange={(v) => update({ dynamics: { ...params.dynamics, punch: v } })}
              />
            </div>

            <div className="flex flex-col gap-3.5 md:border-l md:border-studio-rule md:pl-8">
              <h3 className="text-xs font-semibold text-ink-primary">Band Drive</h3>
              {BAND_META.map((b) => (
                <SliderControl
                  key={b.key}
                  id={`dyn-band-${b.key}`}
                  label={b.label}
                  sublabel={b.freq}
                  value={params.dynamics.band_drive[b.key]}
                  min={0}
                  max={1}
                  step={0.01}
                  defaultValue={0.3}
                  display={`${Math.round(params.dynamics.band_drive[b.key] * 100)}%`}
                  onChange={(v) =>
                    update({
                      dynamics: {
                        ...params.dynamics,
                        band_drive: { ...params.dynamics.band_drive, [b.key]: v },
                      },
                    })
                  }
                />
              ))}
            </div>
          </div>
        )}

        {/* IMAGER */}
        {activeTab === 'imager' && (
          <div className="grid grid-cols-1 md:grid-cols-2 gap-6 md:gap-8">
            <div className="flex flex-col gap-4">
              <h3 className="text-xs font-semibold text-ink-primary">Stereo Control</h3>

              <SliderControl
                id="img-amount"
                label="Match Amount"
                value={params.imager.amount}
                min={0}
                max={1}
                step={0.01}
                defaultValue={0.7}
                display={`${Math.round(params.imager.amount * 100)}%`}
                onChange={(v) => update({ imager: { ...params.imager, amount: v } })}
              />

              <SliderControl
                id="img-mono-bass"
                label="Mono Bass Cutoff"
                value={params.imager.mono_bass_hz}
                min={0}
                max={220}
                step={5}
                defaultValue={110}
                tone="steel"
                display={
                  params.imager.mono_bass_hz < 40 ? 'Off' : `${Math.round(params.imager.mono_bass_hz)} Hz`
                }
                onChange={(v) => update({ imager: { ...params.imager, mono_bass_hz: v } })}
              />
            </div>

            <div className="flex flex-col gap-3.5 md:border-l md:border-studio-rule md:pl-8">
              <div className="flex items-baseline justify-between">
                <h3 className="text-xs font-semibold text-ink-primary">Band Width</h3>
                <span className="text-xs text-ink-muted">Mono to Wide</span>
              </div>
              {BAND_META.map((b) => {
                const w = params.imager.band_width[b.key];
                return (
                  <BipolarSlider
                    key={b.key}
                    id={`img-band-${b.key}`}
                    label={b.label}
                    sublabel={b.freq}
                    value={w}
                    min={-1}
                    max={1}
                    step={0.02}
                    defaultValue={0}
                    display={`${w >= 0 ? '+' : ''}${Math.round(w * 100)}%`}
                    onChange={(v) =>
                      update({
                        imager: {
                          ...params.imager,
                          band_width: { ...params.imager.band_width, [b.key]: v },
                        },
                      })
                    }
                  />
                );
              })}
            </div>
          </div>
        )}

        {/* EXCITER */}
        {activeTab === 'exciter' && (
          <div className="grid grid-cols-1 md:grid-cols-2 gap-6 md:gap-8">
            <div className="flex flex-col gap-4">
              <h3 className="text-xs font-semibold text-ink-primary">Harmonic Saturation</h3>
              <SliderControl
                id="exc-drive"
                label="Drive Mix"
                value={params.exciter.amount}
                min={0}
                max={1}
                step={0.01}
                defaultValue={0.18}
                display={`${Math.round(params.exciter.amount * 100)}%`}
                onChange={(v) => update({ exciter: { ...params.exciter, amount: v } })}
              />
            </div>

            <div className="flex flex-col gap-3 md:border-l md:border-studio-rule md:pl-8">
              <h3 id="exciter-mode-heading" className="text-xs font-semibold text-ink-primary">
                Character Mode
              </h3>
              <div
                role="radiogroup"
                aria-labelledby="exciter-mode-heading"
                className="flex bg-studio-canvas rounded p-0.5 border border-studio-rule gap-0.5"
              >
                {(
                  [
                    { id: 'tape', name: 'Tape' },
                    { id: 'tube', name: 'Tube' },
                    { id: 'crisp', name: 'Crisp' },
                  ] as const
                ).map((mode) => {
                  const active = params.exciter.mode === mode.id;
                  return (
                    <button
                      key={mode.id}
                      type="button"
                      role="radio"
                      aria-checked={active}
                      onClick={() => update({ exciter: { ...params.exciter, mode: mode.id } })}
                      className={`flex-1 min-h-[44px] lg:min-h-[32px] px-3 rounded-[3px] text-xs transition-colors duration-100 ${
                        active
                          ? 'bg-studio-raised text-ink-primary font-semibold'
                          : 'text-ink-muted hover:text-ink-secondary'
                      }`}
                    >
                      {mode.name}
                    </button>
                  );
                })}
              </div>
              <p className="text-xs text-ink-muted leading-relaxed">
                {params.exciter.mode === 'tape'
                  ? 'Soft odd-harmonic saturation for low-mid density.'
                  : params.exciter.mode === 'tube'
                  ? 'Asymmetric even harmonics for midrange weight.'
                  : 'Upper-band harmonic sheen focused above 3 kHz.'}
              </p>
            </div>
          </div>
        )}

        {/* MAXIMIZER */}
        {activeTab === 'maximizer' && (
          <div className="grid grid-cols-1 md:grid-cols-2 gap-6 md:gap-8">
            <div className="flex flex-col gap-4">
              <div className="flex items-center justify-between gap-2 flex-wrap">
                <h3 className="text-xs font-semibold text-ink-primary">Loudness Target</h3>
                <div className="flex items-center gap-1.5 flex-wrap">
                  {refLufs !== undefined && (
                    <button
                      type="button"
                      onClick={() =>
                        update({
                          maximizer: {
                            ...params.maximizer,
                            target_lufs: Math.max(-16, Math.min(-6.5, Number(refLufs.toFixed(1)))),
                          },
                        })
                      }
                      className="min-h-[44px] lg:min-h-[26px] px-2.5 rounded bg-studio-raised border border-accent-steel text-accent-steel text-xs hover:bg-[#30302C]"
                    >
                      Ref ({refLufs.toFixed(1)})
                    </button>
                  )}
                  <button
                    type="button"
                    onClick={() => update({ maximizer: { ...params.maximizer, target_lufs: -14.0 } })}
                    className="min-h-[44px] lg:min-h-[26px] px-2.5 rounded bg-studio-raised border border-studio-border text-ink-secondary hover:text-ink-primary text-xs"
                  >
                    -14 LUFS
                  </button>
                  <button
                    type="button"
                    onClick={() => update({ maximizer: { ...params.maximizer, target_lufs: -8.0 } })}
                    className="min-h-[44px] lg:min-h-[26px] px-2.5 rounded bg-studio-raised border border-studio-border text-ink-secondary hover:text-ink-primary text-xs"
                  >
                    -8 LUFS
                  </button>
                </div>
              </div>

              <SliderControl
                id="max-lufs"
                label="Target Loudness"
                value={params.maximizer.target_lufs}
                min={-18}
                max={-6}
                step={0.1}
                defaultValue={-10.5}
                display={`${params.maximizer.target_lufs.toFixed(1)} LUFS`}
                onChange={(v) => update({ maximizer: { ...params.maximizer, target_lufs: v } })}
              />

              <SliderControl
                id="max-ceiling"
                label="True-Peak Ceiling"
                value={params.maximizer.ceiling_dbtp}
                min={-3.0}
                max={-0.1}
                step={0.1}
                defaultValue={-1.0}
                tone="neutral"
                display={`${params.maximizer.ceiling_dbtp.toFixed(1)} dBTP`}
                onChange={(v) => update({ maximizer: { ...params.maximizer, ceiling_dbtp: v } })}
              />
            </div>

            <div className="flex flex-col gap-4 md:border-l md:border-studio-rule md:pl-8">
              <h3 className="text-xs font-semibold text-ink-primary">Limiter Response</h3>

              <SliderControl
                id="max-release"
                label="Release"
                value={params.maximizer.release_ms}
                min={20}
                max={250}
                step={5}
                defaultValue={85}
                tone="neutral"
                display={`${Math.round(params.maximizer.release_ms)} ms`}
                onChange={(v) => update({ maximizer: { ...params.maximizer, release_ms: v } })}
              />

              <SliderControl
                id="max-softclip"
                label="Soft-Clip"
                value={params.maximizer.soft_clip}
                min={0}
                max={0.8}
                step={0.02}
                defaultValue={0.2}
                tone="neutral"
                display={`${Math.round(params.maximizer.soft_clip * 100)}%`}
                onChange={(v) => update({ maximizer: { ...params.maximizer, soft_clip: v } })}
              />
            </div>
          </div>
        )}
      </div>
    </section>
  );
};
