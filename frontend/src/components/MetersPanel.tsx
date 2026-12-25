import React from 'react';
import type { LiveMeterSnapshot } from '../audio/abPlayer';
import type { AssistantInsight, BandName, TrackAnalysis } from '../types';

interface MetersPanelProps {
  target?: TrackAnalysis | null;
  reference?: TrackAnalysis | null;
  master?: TrackAnalysis | null;
  insights: AssistantInsight[];
  refLabel: string;
  liveMeters: LiveMeterSnapshot;
  isPlaying: boolean;
}

const BAND_ORDER: { key: BandName; label: string }[] = [
  { key: 'low', label: 'Sub / Bass' },
  { key: 'low_mid', label: 'Low-Mid' },
  { key: 'high_mid', label: 'High-Mid' },
  { key: 'high', label: 'High / Air' },
];

function linearToMeterPct(lin: number): number {
  if (lin <= 0.001) return 0;
  const db = 20 * Math.log10(lin);
  return Math.max(0, Math.min(100, ((db + 48) / 48) * 100));
}

const LevelBar: React.FC<{ channel: 'L' | 'R'; peak: number; rms: number }> = ({
  channel,
  peak,
  rms,
}) => {
  const rmsPct = linearToMeterPct(rms);
  const peakPct = linearToMeterPct(peak);
  const isHot = peakPct >= 92;

  return (
    <div className="flex items-center gap-2">
      <span className="text-xs font-mono text-ink-muted w-3 shrink-0">{channel}</span>
      <div
        aria-hidden="true"
        className="relative flex-1 h-2 bg-studio-plot rounded-[2px] overflow-hidden"
      >
        <div
          className={`h-full ${isHot ? 'bg-signal-clip' : 'bg-accent-amber'}`}
          style={{ width: `${rmsPct}%` }}
        />
        {peakPct > 0 && (
          <div
            className={`absolute top-0 bottom-0 w-[2px] ${
              isHot ? 'bg-signal-clip' : 'bg-ink-primary'
            }`}
            style={{ left: `calc(${Math.min(99, peakPct)}% - 1px)` }}
          />
        )}
      </div>
    </div>
  );
};

export const MetersPanel: React.FC<MetersPanelProps> = ({
  target,
  reference,
  master,
  insights,
  refLabel,
  liveMeters,
  isPlaying,
}) => {
  const active = master ?? target;

  const lufsOrig = target ? target.integrated_lufs.toFixed(1) : '--';
  const lufsMst = master ? master.integrated_lufs.toFixed(1) : '--';
  const lufsRef = reference ? reference.integrated_lufs.toFixed(1) : '--';
  const lufsDelta =
    active && reference ? active.integrated_lufs - reference.integrated_lufs : null;

  const peakOrig = target?.true_peak_dbtp !== undefined ? `${target.true_peak_dbtp.toFixed(1)} dBTP` : '--';
  const peakMst = master?.true_peak_dbtp !== undefined ? `${master.true_peak_dbtp.toFixed(1)} dBTP` : '--';
  const peakRef =
    reference?.true_peak_dbtp !== undefined ? `${reference.true_peak_dbtp.toFixed(1)}` : '-1.0';
  const peakIsHot = master?.true_peak_dbtp !== undefined && master.true_peak_dbtp > -0.2;

  const crestVal = active ? `${active.crest_factor_db.toFixed(1)} dB` : '--';
  const crestRef = reference ? `${reference.crest_factor_db.toFixed(1)}` : '--';

  const widthVal = active ? `${Math.round(active.stereo_width * 100)}%` : '--';
  const widthRef = reference ? `${Math.round(reference.stereo_width * 100)}%` : '--';

  const phaseVal = isPlaying ? liveMeters.correlation : active?.phase_correlation;
  const phaseRisk = phaseVal !== undefined && phaseVal < 0.1;

  return (
    <aside
      aria-label="Output meters and analysis notes"
      className="bg-studio-surface xl:border-l border-t xl:border-t-0 border-studio-rule flex flex-col xl:h-full xl:overflow-hidden"
    >
      {/* Loudness & Live Level */}
      <section aria-labelledby="output-meters-heading" className="p-4 border-b border-studio-rule shrink-0">
        <div className="flex items-baseline justify-between gap-2">
          <h2 id="output-meters-heading" className="text-xs font-semibold text-ink-primary">
            Output Meters
          </h2>
          <span className="text-xs text-ink-muted">
            {isPlaying ? 'Playing' : master ? 'Master' : target ? 'Original' : 'Idle'}
          </span>
        </div>

        <div className="mt-3 flex items-baseline justify-between gap-2">
          <div className="font-mono tabular-nums text-2xl font-semibold text-accent-amber leading-none">
            {master ? lufsMst : lufsOrig}
            <span className="text-xs font-normal text-ink-muted ml-1.5">LUFS</span>
          </div>
          {lufsDelta !== null && (
            <span className="font-mono tabular-nums text-xs text-accent-steel">
              {lufsDelta >= 0 ? '+' : ''}
              {lufsDelta.toFixed(1)} vs Ref
            </span>
          )}
        </div>

        <div className="mt-2 flex items-center justify-between text-xs font-mono tabular-nums text-ink-muted">
          <span>Orig {lufsOrig}</span>
          <span className="text-accent-steel">Ref {lufsRef}</span>
        </div>

        <div className="mt-3.5 flex flex-col gap-1.5" aria-label="Stereo live level">
          <LevelBar channel="L" peak={liveMeters.peakL} rms={liveMeters.rmsL} />
          <LevelBar channel="R" peak={liveMeters.peakR} rms={liveMeters.rmsR} />
        </div>
      </section>

      {/* Key Metrics Table */}
      <section aria-label="Technical measurements" className="px-4 py-3 border-b border-studio-rule shrink-0">
        <dl className="flex flex-col gap-2 text-xs">
          <div className="flex items-baseline justify-between gap-2">
            <dt className="text-ink-secondary">True Peak</dt>
            <dd className="font-mono tabular-nums flex items-baseline gap-2">
              {peakIsHot && (
                <span className="font-sans text-xs font-medium text-signal-clip">Clip Risk</span>
              )}
              <span className={peakIsHot ? 'text-signal-clip font-semibold' : 'text-ink-primary'}>
                {master ? peakMst : peakOrig}
              </span>
              <span className="text-ink-muted">/{peakRef}</span>
            </dd>
          </div>

          <div className="flex items-baseline justify-between gap-2">
            <dt className="text-ink-secondary">Crest Factor</dt>
            <dd className="font-mono tabular-nums flex items-baseline gap-2">
              <span className="text-ink-primary">{crestVal}</span>
              <span className="text-ink-muted">/{crestRef}</span>
            </dd>
          </div>

          <div className="flex items-baseline justify-between gap-2">
            <dt className="text-ink-secondary">Stereo Width</dt>
            <dd className="font-mono tabular-nums flex items-baseline gap-2">
              <span className="text-ink-primary">{widthVal}</span>
              <span className="text-ink-muted">/{widthRef}</span>
            </dd>
          </div>

          <div className="flex items-baseline justify-between gap-2">
            <dt className="text-ink-secondary">Phase</dt>
            <dd className="font-mono tabular-nums flex items-baseline gap-2">
              {phaseRisk && (
                <span className="font-sans text-xs font-medium text-signal-clip">Phase Risk</span>
              )}
              <span className={phaseRisk ? 'text-signal-clip font-semibold' : 'text-ink-primary'}>
                {phaseVal !== undefined ? `${phaseVal >= 0 ? '+' : ''}${phaseVal.toFixed(2)}` : '--'}
              </span>
            </dd>
          </div>
        </dl>
      </section>

      {/* Stereo Width by Band */}
      <section aria-labelledby="band-width-heading" className="p-4 border-b border-studio-rule shrink-0">
        <div className="flex items-baseline justify-between gap-2 mb-3">
          <h2 id="band-width-heading" className="text-xs font-semibold text-ink-primary">
            Band Width
          </h2>
          <span className="text-xs text-ink-muted truncate max-w-[140px]" title={refLabel}>
            Marker: {refLabel}
          </span>
        </div>

        <div className="flex flex-col gap-2.5">
          {BAND_ORDER.map(({ key, label }) => {
            const mW = active?.bands?.[key]?.stereo_width ?? 0;
            const rW = reference?.bands?.[key]?.stereo_width ?? 0;

            return (
              <div key={key} className="flex flex-col gap-1">
                <div className="flex items-baseline justify-between text-xs">
                  <span className="text-ink-secondary">{label}</span>
                  <span className="font-mono tabular-nums text-ink-primary">
                    {active ? `${Math.round(mW * 100)}%` : '--'}
                    {reference && (
                      <span className="text-ink-muted ml-1">/{Math.round(rW * 100)}%</span>
                    )}
                  </span>
                </div>
                <div className="relative h-1.5 bg-studio-plot rounded-[2px] overflow-hidden">
                  {active && (
                    <div
                      className="h-full bg-accent-steel"
                      style={{ width: `${Math.min(100, mW * 140)}%` }}
                    />
                  )}
                  {reference && (
                    <div
                      className="absolute top-0 bottom-0 w-[2px] bg-accent-amber"
                      style={{ left: `${Math.min(98, rW * 140)}%` }}
                      title={`${refLabel} width target: ${Math.round(rW * 100)}%`}
                    />
                  )}
                </div>
              </div>
            );
          })}
        </div>
      </section>

      {/* Assistant Notes */}
      <section
        aria-labelledby="analysis-notes-heading"
        className="flex-1 flex flex-col min-h-[120px] xl:min-h-0 overflow-hidden"
      >
        <div className="px-4 py-2.5 border-b border-studio-rule flex items-baseline justify-between shrink-0">
          <h2 id="analysis-notes-heading" className="text-xs font-semibold text-ink-primary">
            Analysis Notes
          </h2>
          {insights.length > 0 && (
            <span className="text-xs font-mono tabular-nums text-ink-muted">{insights.length}</span>
          )}
        </div>

        <div className="flex-1 overflow-y-auto divide-y divide-studio-rule">
          {insights.length > 0 ? (
            insights.map((ins, i) => (
              <div key={i} className="px-4 py-2.5 text-xs leading-relaxed">
                <span className="font-semibold text-ink-primary mr-1.5">{ins.module}:</span>
                <span className="text-ink-secondary">{ins.message}</span>
              </div>
            ))
          ) : (
            <div className="p-4 text-xs text-ink-muted leading-relaxed">
              No analysis run yet. Open a track above and select Analyze &amp; Master to match EQ, dynamics, width, and loudness.
            </div>
          )}
        </div>
      </section>
    </aside>
  );
};
