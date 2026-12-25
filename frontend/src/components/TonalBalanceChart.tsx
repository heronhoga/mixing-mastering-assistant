import React, { useMemo, useRef, useState } from 'react';
import type { MasteringParams, TrackAnalysis } from '../types';

type TrimField = 'low_trim_db' | 'low_mid_trim_db' | 'high_mid_trim_db' | 'high_trim_db';

interface TonalBalanceChartProps {
  target?: TrackAnalysis | null;
  reference?: TrackAnalysis | null;
  master?: TrackAnalysis | null;
  params?: MasteringParams | null;
  refLabel: string;
  onChangeTrim?: (field: TrimField, value: number) => void;
}

const GRID_FREQS = [30, 60, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
const GRID_DBS = [-12, -6, 0, 6, 12];
const MIN_F = 24;
const MAX_F = 19500;
const MIN_DB = -14;
const MAX_DB = 14;

const W = 860;
const H = 240;
const PAD = { left: 40, right: 16, top: 16, bottom: 26 };
const PLOT_W = W - PAD.left - PAD.right;
const PLOT_H = H - PAD.top - PAD.bottom;

const TRIM_NODES: { field: TrimField; freq: number; label: string }[] = [
  { field: 'low_trim_db', freq: 72, label: 'Low Trim' },
  { field: 'low_mid_trim_db', freq: 320, label: 'Low-Mid Trim' },
  { field: 'high_mid_trim_db', freq: 1800, label: 'High-Mid Trim' },
  { field: 'high_trim_db', freq: 7500, label: 'High Trim' },
];

function freqToX(f: number): number {
  const ratio =
    (Math.log2(Math.max(MIN_F, Math.min(MAX_F, f))) - Math.log2(MIN_F)) /
    (Math.log2(MAX_F) - Math.log2(MIN_F));
  return PAD.left + ratio * PLOT_W;
}

function dbToY(db: number): number {
  const clamped = Math.max(MIN_DB, Math.min(MAX_DB, db));
  const ratio = (clamped - MIN_DB) / (MAX_DB - MIN_DB);
  return PAD.top + (1 - ratio) * PLOT_H;
}

function yToDb(y: number): number {
  const ratio = 1 - (y - PAD.top) / PLOT_H;
  return MIN_DB + ratio * (MAX_DB - MIN_DB);
}

function buildPath(freqs: number[], vals: number[]): string {
  if (!freqs.length || freqs.length !== vals.length) return '';
  return freqs
    .map((f, i) => `${i === 0 ? 'M' : 'L'} ${freqToX(f).toFixed(1)} ${dbToY(vals[i]).toFixed(1)}`)
    .join(' ');
}

export const TonalBalanceChart: React.FC<TonalBalanceChartProps> = ({
  target,
  reference,
  master,
  params,
  refLabel,
  onChangeTrim,
}) => {
  const [showOrig, setShowOrig] = useState(true);
  const [showRef, setShowRef] = useState(true);
  const [showMaster, setShowMaster] = useState(true);
  const [showEq, setShowEq] = useState(true);
  const [hoverIdx, setHoverIdx] = useState<number | null>(null);
  const [draggingNode, setDraggingNode] = useState<TrimField | null>(null);

  const svgRef = useRef<SVGSVGElement | null>(null);

  const freqs = target?.spectrum?.freqs_hz ?? reference?.spectrum?.freqs_hz ?? [];

  const eqCurve = useMemo(() => {
    if (!params || !freqs.length || !params.match_eq.enabled) return null;
    const { curve_db, amount, low_trim_db, low_mid_trim_db, high_mid_trim_db, high_trim_db } =
      params.match_eq;
    return freqs.map((f, i) => {
      const logF = Math.log2(f);
      const lowW = 1 / (1 + Math.exp((logF - Math.log2(120)) * 2.5));
      const lmW = Math.exp(-0.5 * Math.pow((logF - Math.log2(320)) / 0.85, 2));
      const hmW = Math.exp(-0.5 * Math.pow((logF - Math.log2(1800)) / 0.9, 2));
      const hiW = 1 / (1 + Math.exp(-(logF - Math.log2(4500)) * 2.5));
      const base = (curve_db[i] ?? 0) * amount;
      return Math.max(
        -12,
        Math.min(
          12,
          base + low_trim_db * lowW + low_mid_trim_db * lmW + high_mid_trim_db * hmW + high_trim_db * hiW
        )
      );
    });
  }, [params, freqs]);

  const handleSvgPointerMove = (e: React.PointerEvent<SVGSVGElement>) => {
    const svg = svgRef.current;
    if (!svg) return;
    const rect = svg.getBoundingClientRect();
    const xSvg = ((e.clientX - rect.left) / rect.width) * W;
    const ySvg = ((e.clientY - rect.top) / rect.height) * H;

    if (draggingNode && onChangeTrim) {
      const db = Math.max(-6, Math.min(6, Math.round(yToDb(ySvg) * 10) / 10));
      onChangeTrim(draggingNode, db);
      return;
    }

    if (!freqs.length) return;
    if (xSvg < PAD.left || xSvg > W - PAD.right) {
      setHoverIdx(null);
      return;
    }
    const ratio = (xSvg - PAD.left) / PLOT_W;
    const f = Math.pow(2, Math.log2(MIN_F) + ratio * (Math.log2(MAX_F) - Math.log2(MIN_F)));
    let best = 0;
    let bestDist = Infinity;
    for (let i = 0; i < freqs.length; i++) {
      const d = Math.abs(Math.log2(freqs[i]) - Math.log2(f));
      if (d < bestDist) {
        bestDist = d;
        best = i;
      }
    }
    setHoverIdx(best);
  };

  const handleSvgPointerUp = (e: React.PointerEvent<SVGSVGElement>) => {
    if (draggingNode) {
      setDraggingNode(null);
      if (e.currentTarget.hasPointerCapture(e.pointerId)) {
        e.currentTarget.releasePointerCapture(e.pointerId);
      }
    }
  };

  const startNodeDrag = (field: TrimField, e: React.PointerEvent<SVGGElement>) => {
    if (!onChangeTrim) return;
    e.stopPropagation();
    svgRef.current?.setPointerCapture(e.pointerId);
    setDraggingNode(field);
  };

  const handleNodeKeyDown = (field: TrimField, currentVal: number, e: React.KeyboardEvent<SVGGElement>) => {
    if (!onChangeTrim) return;
    let next: number | null = null;
    if (e.key === 'ArrowUp' || e.key === 'ArrowRight') next = Math.min(6, Number((currentVal + 0.2).toFixed(1)));
    else if (e.key === 'ArrowDown' || e.key === 'ArrowLeft') next = Math.max(-6, Number((currentVal - 0.2).toFixed(1)));
    else if (e.key === 'Home') next = -6;
    else if (e.key === 'End') next = 6;
    else if (e.key === 'Backspace' || e.key === 'Delete') next = 0;
    if (next !== null) {
      e.preventDefault();
      onChangeTrim(field, next);
    }
  };

  return (
    <section
      aria-labelledby="tonal-balance-heading"
      className="bg-studio-surface border-b border-studio-rule flex flex-col"
    >
      {/* Header & Trace Visibility Toggles */}
      <div className="px-4 py-2.5 border-b border-studio-rule flex items-center justify-between flex-wrap gap-2">
        <div className="flex items-baseline gap-3 min-w-0">
          <h2 id="tonal-balance-heading" className="text-xs font-semibold text-ink-primary">
            Tonal Balance
          </h2>
          {onChangeTrim && params?.match_eq.enabled && (
            <span className="text-xs text-ink-muted hidden md:inline">
              Drag handles to adjust 4-band trim
            </span>
          )}
        </div>

        <div className="flex items-center gap-1 flex-wrap text-xs" role="group" aria-label="Spectrum curves">
          <button
            type="button"
            aria-pressed={showOrig}
            onClick={() => setShowOrig((v) => !v)}
            className={`min-h-[44px] lg:min-h-[28px] px-2.5 rounded flex items-center gap-1.5 text-xs transition-colors duration-100 ${
              showOrig ? 'bg-studio-raised text-ink-primary' : 'text-ink-muted hover:text-ink-secondary'
            }`}
          >
            <span aria-hidden="true" className="w-2.5 h-[2px] bg-[#9B978F] inline-block" />
            Original
          </button>

          <button
            type="button"
            aria-pressed={showRef}
            onClick={() => setShowRef((v) => !v)}
            className={`min-h-[44px] lg:min-h-[28px] px-2.5 rounded flex items-center gap-1.5 text-xs transition-colors duration-100 ${
              showRef ? 'bg-studio-raised text-accent-steel' : 'text-ink-muted hover:text-ink-secondary'
            }`}
          >
            <span
              aria-hidden="true"
              className="w-2.5 border-t-2 border-dashed border-accent-steel inline-block"
            />
            <span className="max-w-[140px] truncate">{refLabel}</span>
          </button>

          <button
            type="button"
            aria-pressed={showMaster}
            onClick={() => setShowMaster((v) => !v)}
            className={`min-h-[44px] lg:min-h-[28px] px-2.5 rounded flex items-center gap-1.5 text-xs transition-colors duration-100 ${
              showMaster ? 'bg-studio-raised text-accent-amber' : 'text-ink-muted hover:text-ink-secondary'
            }`}
          >
            <span aria-hidden="true" className="w-2.5 h-[2px] bg-accent-amber inline-block" />
            Master
          </button>

          <button
            type="button"
            aria-pressed={showEq}
            onClick={() => setShowEq((v) => !v)}
            className={`min-h-[44px] lg:min-h-[28px] px-2.5 rounded flex items-center gap-1.5 text-xs transition-colors duration-100 ${
              showEq ? 'bg-studio-raised text-ink-primary' : 'text-ink-muted hover:text-ink-secondary'
            }`}
          >
            <span aria-hidden="true" className="w-2.5 h-[2px] bg-[#D8D3C8] inline-block" />
            EQ Curve
          </button>
        </div>
      </div>

      {/* Spectrum Plot */}
      <div className="relative w-full bg-studio-plot overflow-hidden">
        <svg
          ref={svgRef}
          width={W}
          height={H}
          viewBox={`0 0 ${W} ${H}`}
          role="img"
          aria-label="Tonal balance spectrum comparison chart"
          className={`w-full h-auto max-h-[248px] select-none block ${draggingNode ? 'cursor-ns-resize' : ''}`}
          onPointerMove={handleSvgPointerMove}
          onPointerUp={handleSvgPointerUp}
          onPointerCancel={handleSvgPointerUp}
          onPointerLeave={() => {
            if (!draggingNode) setHoverIdx(null);
          }}
        >
          {/* Horizontal dB Grid */}
          {GRID_DBS.map((db) => {
            const y = dbToY(db);
            return (
              <g key={db}>
                <line
                  x1={PAD.left}
                  x2={W - PAD.right}
                  y1={y}
                  y2={y}
                  stroke={db === 0 ? '#4A4842' : '#20201D'}
                  strokeWidth={1}
                />
                <text
                  x={PAD.left - 8}
                  y={y + 3.5}
                  textAnchor="end"
                  fill={db === 0 ? '#B2AEA6' : '#9B978F'}
                  fontSize="11"
                  fontFamily="monospace"
                >
                  {db > 0 ? `+${db}` : db}
                </text>
              </g>
            );
          })}

          {/* Vertical Frequency Grid */}
          {GRID_FREQS.map((f) => {
            const x = freqToX(f);
            return (
              <g key={f}>
                <line x1={x} x2={x} y1={PAD.top} y2={H - PAD.bottom} stroke="#1B1B18" strokeWidth="1" />
                <text
                  x={x}
                  y={H - 8}
                  textAnchor="middle"
                  fill="#9B978F"
                  fontSize="11"
                  fontFamily="monospace"
                >
                  {f >= 1000 ? `${f / 1000}k` : f}
                </text>
              </g>
            );
          })}

          {/* Match EQ Curve */}
          {showEq && eqCurve && (
            <path d={buildPath(freqs, eqCurve)} fill="none" stroke="#D8D3C8" strokeOpacity="0.65" strokeWidth="1.5" />
          )}

          {/* Original Spectrum */}
          {showOrig && target?.spectrum && (
            <path
              d={buildPath(target.spectrum.freqs_hz, target.spectrum.relative_db)}
              fill="none"
              stroke="#9B978F"
              strokeWidth="1.5"
            />
          )}

          {/* Reference Spectrum */}
          {showRef && reference?.spectrum && (
            <path
              d={buildPath(reference.spectrum.freqs_hz, reference.spectrum.relative_db)}
              fill="none"
              stroke="#84AEC4"
              strokeWidth="1.75"
              strokeDasharray="5 3"
            />
          )}

          {/* Master Output Spectrum (Primary focal trace) */}
          {showMaster && master?.spectrum && (
            <path
              d={buildPath(master.spectrum.freqs_hz, master.spectrum.relative_db)}
              fill="none"
              stroke="#E29534"
              strokeWidth="2.2"
            />
          )}

          {/* Interactive 4-Band Trim Handles (only when spectrum data is loaded) */}
          {showEq &&
            freqs.length > 0 &&
            params?.match_eq.enabled &&
            onChangeTrim &&
            TRIM_NODES.map((node) => {
              const trimVal = params.match_eq[node.field];
              const cx = freqToX(node.freq);
              const cy = dbToY(trimVal);
              const isDragging = draggingNode === node.field;
              return (
                <g
                  key={node.field}
                  role="slider"
                  tabIndex={0}
                  aria-label={node.label}
                  aria-valuemin={-6}
                  aria-valuemax={6}
                  aria-valuenow={trimVal}
                  aria-valuetext={`${trimVal >= 0 ? '+' : ''}${trimVal.toFixed(1)} dB`}
                  onPointerDown={(e) => startNodeDrag(node.field, e)}
                  onDoubleClick={(e) => {
                    e.stopPropagation();
                    onChangeTrim(node.field, 0);
                  }}
                  onKeyDown={(e) => handleNodeKeyDown(node.field, trimVal, e)}
                  className="cursor-ns-resize focus-visible:outline focus-visible:outline-2 focus-visible:outline-accent-amber"
                >
                  <circle cx={cx} cy={cy} r={16} fill="transparent" />
                  <rect
                    x={cx - 5}
                    y={cy - 5}
                    width={10}
                    height={10}
                    rx={2}
                    fill={isDragging ? '#E29534' : '#1B1B19'}
                    stroke={isDragging ? '#ECEAE4' : '#D8D3C8'}
                    strokeWidth={1.5}
                  />
                  {(isDragging || Math.abs(trimVal) >= 0.1) && (
                    <text
                      x={cx}
                      y={cy - 10}
                      textAnchor="middle"
                      fill="#ECEAE4"
                      fontSize="11"
                      fontFamily="monospace"
                    >
                      {trimVal >= 0 ? '+' : ''}
                      {trimVal.toFixed(1)}
                    </text>
                  )}
                </g>
              );
            })}

          {/* Hover Frequency Line */}
          {hoverIdx !== null && freqs[hoverIdx] !== undefined && !draggingNode && (
            <line
              x1={freqToX(freqs[hoverIdx])}
              x2={freqToX(freqs[hoverIdx])}
              y1={PAD.top}
              y2={H - PAD.bottom}
              stroke="#73706A"
              strokeWidth="1"
              strokeDasharray="2 2"
            />
          )}

          {/* Actionable Empty State (R-27) */}
          {!freqs.length && (
            <text x={W / 2} y={H / 2 + 4} textAnchor="middle" fill="#B2AEA6" fontSize="13">
              No spectrum data yet. Open a track or choose a reference preset above.
            </text>
          )}
        </svg>

        {/* Cursor Readout */}
        {hoverIdx !== null && freqs[hoverIdx] !== undefined && !draggingNode && (
          <div className="absolute top-2.5 right-3 bg-studio-surface border border-studio-border rounded px-2.5 py-1 text-xs font-mono tabular-nums flex items-center gap-3 pointer-events-none">
            <span className="text-ink-primary">
              {freqs[hoverIdx] >= 1000
                ? `${(freqs[hoverIdx] / 1000).toFixed(2)} kHz`
                : `${Math.round(freqs[hoverIdx])} Hz`}
            </span>
            {target?.spectrum && (
              <span className="text-ink-secondary">
                Orig {target.spectrum.relative_db[hoverIdx]?.toFixed(1)} dB
              </span>
            )}
            {reference?.spectrum && (
              <span className="text-accent-steel">
                Ref {reference.spectrum.relative_db[hoverIdx]?.toFixed(1)} dB
              </span>
            )}
            {master?.spectrum && (
              <span className="text-accent-amber">
                Master {master.spectrum.relative_db[hoverIdx]?.toFixed(1)} dB
              </span>
            )}
            {eqCurve && (
              <span className="text-ink-primary">
                EQ {eqCurve[hoverIdx] >= 0 ? '+' : ''}
                {eqCurve[hoverIdx].toFixed(1)} dB
              </span>
            )}
          </div>
        )}
      </div>
    </section>
  );
};
