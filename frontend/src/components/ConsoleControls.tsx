import React, { useRef, useState } from 'react';

type Tone = 'amber' | 'neutral' | 'steel';

const TONE_HEX: Record<Tone, string> = {
  amber: '#E29534',
  neutral: '#C8C3B9',
  steel: '#84AEC4',
};

function clamp(v: number, min: number, max: number): number {
  return Math.max(min, Math.min(max, v));
}

function quantize(v: number, min: number, max: number, step: number): number {
  const clamped = clamp(v, min, max);
  const steps = Math.round((clamped - min) / step);
  const precision = step.toString().includes('.') ? step.toString().split('.')[1].length : 0;
  return Number(clamp(min + steps * step, min, max).toFixed(precision));
}

export interface SliderControlProps {
  id: string;
  label: string;
  sublabel?: string;
  value: number;
  min: number;
  max: number;
  step: number;
  defaultValue?: number;
  display: string;
  onChange: (v: number) => void;
  tone?: Tone;
}

export const SliderControl: React.FC<SliderControlProps> = ({
  id,
  label,
  sublabel,
  value,
  min,
  max,
  step,
  defaultValue,
  display,
  onChange,
  tone = 'amber',
}) => {
  const pct = max === min ? 0 : clamp((value - min) / (max - min), 0, 1) * 100;
  const fillColor = TONE_HEX[tone];

  return (
    <div className="flex flex-col gap-1 min-w-0">
      <div className="flex items-baseline justify-between gap-2 text-xs">
        <label htmlFor={id} className="text-ink-secondary truncate">
          {label}
          {sublabel && <span className="text-ink-muted ml-1.5">{sublabel}</span>}
        </label>
        <span className="font-mono tabular-nums text-ink-primary shrink-0">{display}</span>
      </div>

      <div className="relative flex items-center h-11 lg:h-7">
        <div
          aria-hidden="true"
          className="absolute left-0 right-0 h-1 bg-studio-rule rounded-[2px] overflow-hidden pointer-events-none"
        >
          <div className="h-full" style={{ width: `${pct}%`, backgroundColor: fillColor }} />
        </div>
        <input
          id={id}
          type="range"
          min={min}
          max={max}
          step={step}
          value={value}
          aria-valuetext={display}
          title={
            defaultValue !== undefined
              ? `${label}: ${display} (double-click to reset)`
              : `${label}: ${display}`
          }
          onChange={(e) => onChange(quantize(Number(e.target.value), min, max, step))}
          onDoubleClick={() => {
            if (defaultValue !== undefined) {
              onChange(quantize(defaultValue, min, max, step));
            }
          }}
          className={`relative z-10 studio-slider studio-slider-overlay ${
            tone === 'neutral' ? 'studio-slider-neutral' : ''
          }`}
          style={{ background: 'transparent' }}
        />
      </div>
    </div>
  );
};

export interface BipolarSliderProps {
  id: string;
  label: string;
  sublabel?: string;
  value: number;
  min: number;
  max: number;
  step: number;
  defaultValue?: number;
  display: string;
  onChange: (v: number) => void;
  positiveTone?: Tone;
  negativeTone?: Tone;
}

export const BipolarSlider: React.FC<BipolarSliderProps> = ({
  id,
  label,
  sublabel,
  value,
  min,
  max,
  step,
  defaultValue = 0,
  display,
  onChange,
  positiveTone = 'amber',
  negativeTone = 'steel',
}) => {
  const trackRef = useRef<HTMLDivElement | null>(null);
  const [dragging, setDragging] = useState(false);

  const valFromX = (clientX: number) => {
    const rect = trackRef.current?.getBoundingClientRect();
    if (!rect || rect.width <= 0) return value;
    const ratio = clamp((clientX - rect.left) / rect.width, 0, 1);
    return quantize(min + ratio * (max - min), min, max, step);
  };

  const handlePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    e.currentTarget.focus();
    e.currentTarget.setPointerCapture(e.pointerId);
    setDragging(true);
    onChange(valFromX(e.clientX));
  };

  const handlePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!dragging) return;
    onChange(valFromX(e.clientX));
  };

  const handlePointerUp = (e: React.PointerEvent<HTMLDivElement>) => {
    if (dragging) {
      setDragging(false);
      if (e.currentTarget.hasPointerCapture(e.pointerId)) {
        e.currentTarget.releasePointerCapture(e.pointerId);
      }
    }
  };

  const handleKeyDown = (e: React.KeyboardEvent<HTMLDivElement>) => {
    const coarse = Math.max(step, (max - min) / 10);
    let next: number | null = null;
    if (e.key === 'ArrowRight' || e.key === 'ArrowUp') next = value + step;
    else if (e.key === 'ArrowLeft' || e.key === 'ArrowDown') next = value - step;
    else if (e.key === 'PageUp') next = value + coarse;
    else if (e.key === 'PageDown') next = value - coarse;
    else if (e.key === 'Home') next = min;
    else if (e.key === 'End') next = max;
    else if (e.key === 'Backspace' || e.key === 'Delete') next = defaultValue;
    if (next !== null) {
      e.preventDefault();
      onChange(quantize(next, min, max, step));
    }
  };

  const zeroNorm = clamp((0 - min) / (max - min), 0, 1) * 100;
  const pct = clamp((value - min) / (max - min), 0, 1) * 100;
  const fillLeft = Math.min(zeroNorm, pct);
  const fillWidth = Math.abs(pct - zeroNorm);
  const fillColor = value < 0 ? TONE_HEX[negativeTone] : TONE_HEX[positiveTone];

  return (
    <div className="flex flex-col gap-1 select-none min-w-0">
      <div className="flex items-baseline justify-between gap-2 text-xs">
        <span className="text-ink-secondary truncate">
          {label}
          {sublabel && <span className="text-ink-muted ml-1.5">{sublabel}</span>}
        </span>
        <span className="font-mono tabular-nums text-ink-primary shrink-0">{display}</span>
      </div>

      <div
        id={id}
        ref={trackRef}
        role="slider"
        tabIndex={0}
        aria-label={label}
        aria-valuemin={min}
        aria-valuemax={max}
        aria-valuenow={value}
        aria-valuetext={display}
        title={`${label}: ${display} (double-click to reset)`}
        onPointerDown={handlePointerDown}
        onPointerMove={handlePointerMove}
        onPointerUp={handlePointerUp}
        onPointerCancel={handlePointerUp}
        onDoubleClick={() => onChange(quantize(defaultValue, min, max, step))}
        onKeyDown={handleKeyDown}
        className="relative h-11 lg:h-7 flex items-center touch-none cursor-pointer rounded"
      >
        <div className="relative w-full h-1 bg-studio-rule rounded-[2px] overflow-hidden">
          <div
            className="absolute top-0 bottom-0"
            style={{ left: `${fillLeft}%`, width: `${fillWidth}%`, backgroundColor: fillColor }}
          />
          <div
            aria-hidden="true"
            className="absolute top-0 bottom-0 w-px bg-studio-border"
            style={{ left: `${zeroNorm}%` }}
          />
        </div>
        <div
          aria-hidden="true"
          className={`absolute top-1/2 -translate-y-1/2 -translate-x-1/2 w-3 h-4 rounded-[2px] border pointer-events-none transition-colors duration-100 ${
            dragging
              ? 'bg-ink-primary border-studio-canvas'
              : 'bg-studio-raised border-studio-borderRaised'
          }`}
          style={{ left: `${pct}%` }}
        />
      </div>
    </div>
  );
};
