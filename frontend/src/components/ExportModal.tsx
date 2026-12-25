import React, { useEffect, useRef, useState } from 'react';
import type { ExportFormat, TrackAnalysis } from '../types';
import { api } from '../api';
import { isDesktopApp, revealInFolder, saveAudioFileDialog } from '../desktop';
import { CheckGlyph, CloseGlyph, ExportTrayGlyph, FolderTrayGlyph } from './ConsoleIcons';

interface ExportModalProps {
  open: boolean;
  onClose: () => void;
  songName: string;
  masterAnalysis: TrackAnalysis | null;
  afconvertAvailable: boolean;
}

const FORMATS: { id: ExportFormat; label: string; ext: string; desc: string }[] = [
  { id: 'wav_24', label: 'WAV 24-bit PCM', ext: 'wav', desc: 'Standard uncompressed master for distribution' },
  { id: 'wav_16', label: 'WAV 16-bit (TPDF Dither)', ext: 'wav', desc: 'CD-ready 16-bit with triangular dither' },
  { id: 'wav_32f', label: 'WAV 32-bit Float', ext: 'wav', desc: 'High-headroom archival master for DAW import' },
  { id: 'flac', label: 'FLAC 24-bit Lossless', ext: 'flac', desc: 'Lossless compressed archival master' },
  { id: 'm4a', label: 'M4A AAC (256 kbps)', ext: 'm4a', desc: 'Compact listening and sharing copy' },
];

export const ExportModal: React.FC<ExportModalProps> = ({
  open,
  onClose,
  songName,
  masterAnalysis,
  afconvertAvailable,
}) => {
  const [format, setFormat] = useState<ExportFormat>('wav_24');
  const [exporting, setExporting] = useState(false);
  const [exportedPath, setExportedPath] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const dialogRef = useRef<HTMLDivElement | null>(null);
  const previousFocusRef = useRef<HTMLElement | null>(null);

  useEffect(() => {
    if (!open) return;
    previousFocusRef.current = document.activeElement as HTMLElement | null;
    const modal = dialogRef.current;
    if (!modal) return;

    const getFocusable = () =>
      modal.querySelectorAll<HTMLElement>(
        'button:not(:disabled), [href], input:not(:disabled), select:not(:disabled), [tabindex]:not([tabindex="-1"])'
      );

    const initial = getFocusable();
    initial[0]?.focus();

    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        onClose();
        return;
      }
      if (e.key !== 'Tab') return;
      const focusable = getFocusable();
      if (focusable.length === 0) return;
      const first = focusable[0];
      const last = focusable[focusable.length - 1];
      if (e.shiftKey && document.activeElement === first) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && document.activeElement === last) {
        e.preventDefault();
        first.focus();
      }
    };

    modal.addEventListener('keydown', onKeyDown);
    return () => {
      modal.removeEventListener('keydown', onKeyDown);
      previousFocusRef.current?.focus();
    };
  }, [open, onClose]);

  if (!open) return null;

  const selectedFmt = FORMATS.find((f) => f.id === format)!;
  const stemBase = songName.replace(/\.[^.]+$/, '') || 'AuraMaster_Output';

  const handleExport = async () => {
    setError(null);
    setExportedPath(null);
    try {
      let destPath: string | null = null;
      if (isDesktopApp()) {
        destPath = await saveAudioFileDialog(
          `${stemBase}_Master.${selectedFmt.ext}`,
          selectedFmt.ext
        );
        if (!destPath) return;
      } else {
        destPath = `/tmp/${stemBase}_Master.${selectedFmt.ext}`;
      }

      setExporting(true);
      const res = await api.exportMaster(destPath, format);
      setExportedPath(res.output_path);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Export failed');
    } finally {
      setExporting(false);
    }
  };

  return (
    <div
      className="fixed inset-0 z-50 bg-black/70 flex items-center justify-center p-4"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        ref={dialogRef}
        role="dialog"
        aria-modal="true"
        aria-labelledby="export-dialog-title"
        aria-describedby="export-dialog-desc"
        className="bg-studio-surface border border-studio-border rounded-md w-full max-w-lg shadow-[0_12px_32px_rgba(0,0,0,0.45)] overflow-hidden flex flex-col"
      >
        {/* Header */}
        <div className="px-5 py-4 border-b border-studio-rule flex items-start justify-between gap-3">
          <div>
            <h2 id="export-dialog-title" className="text-sm font-semibold text-ink-primary">
              Export Mastered Audio
            </h2>
            <p id="export-dialog-desc" className="text-xs text-ink-muted mt-0.5">
              Choose an output format for the final rendered master.
            </p>
          </div>
          <button
            type="button"
            onClick={onClose}
            aria-label="Close export dialog"
            className="min-h-[44px] min-w-[44px] lg:min-h-[30px] lg:min-w-[30px] rounded bg-studio-raised hover:bg-[#30302C] border border-studio-rule text-ink-secondary hover:text-ink-primary flex items-center justify-center transition-colors duration-100"
          >
            <CloseGlyph className="w-4 h-4" />
          </button>
        </div>

        <div className="p-5 flex flex-col gap-4">
          {/* Output Summary */}
          {masterAnalysis && (
            <div className="flex items-center justify-between gap-3 pb-3 border-b border-studio-rule text-xs font-mono tabular-nums flex-wrap">
              <div>
                <span className="font-sans text-ink-muted mr-1.5">Loudness</span>
                <span className="text-accent-amber font-semibold">
                  {masterAnalysis.integrated_lufs.toFixed(1)} LUFS
                </span>
              </div>
              <div>
                <span className="font-sans text-ink-muted mr-1.5">True Peak</span>
                <span className="text-ink-primary">
                  {(masterAnalysis.true_peak_dbtp ?? -1).toFixed(1)} dBTP
                </span>
              </div>
              <div>
                <span className="font-sans text-ink-muted mr-1.5">Sample Rate</span>
                <span className="text-ink-primary">
                  {((masterAnalysis.sample_rate ?? 44100) / 1000).toFixed(1)} kHz
                </span>
              </div>
            </div>
          )}

          {/* Format List */}
          <div
            role="radiogroup"
            aria-label="Export file format"
            className="border border-studio-rule rounded divide-y divide-studio-rule overflow-hidden"
          >
            {FORMATS.map((f) => {
              const disabled = f.id === 'm4a' && !afconvertAvailable;
              const checked = format === f.id;
              return (
                <button
                  key={f.id}
                  type="button"
                  role="radio"
                  aria-checked={checked}
                  disabled={disabled}
                  onClick={() => setFormat(f.id)}
                  className={`w-full min-h-[44px] px-3.5 py-2.5 text-left transition-colors duration-100 flex items-center justify-between gap-3 disabled:opacity-40 ${
                    checked
                      ? 'bg-studio-raised text-ink-primary'
                      : 'bg-studio-canvas text-ink-secondary hover:bg-studio-surface'
                  }`}
                >
                  <div className="flex items-start gap-2.5 min-w-0">
                    <span
                      aria-hidden="true"
                      className={`w-3.5 h-3.5 mt-0.5 rounded-full shrink-0 border flex items-center justify-center ${
                        checked ? 'border-accent-amber' : 'border-studio-border'
                      }`}
                    >
                      {checked && <span className="w-1.5 h-1.5 rounded-full bg-accent-amber" />}
                    </span>
                    <div className="min-w-0">
                      <div className="text-xs font-medium text-ink-primary">{f.label}</div>
                      <div className="text-xs text-ink-muted">{f.desc}</div>
                    </div>
                  </div>
                  <span className="font-mono text-xs text-ink-secondary shrink-0">.{f.ext}</span>
                </button>
              );
            })}
          </div>

          {error && (
            <div
              role="alert"
              className="bg-signal-clipBg border border-signal-clip rounded px-3 py-2 text-xs text-signal-clipInk"
            >
              Export failed: {error}
            </div>
          )}

          {exportedPath && (
            <div
              role="status"
              className="bg-studio-canvas border border-studio-border rounded px-3 py-2.5 text-xs text-ink-primary flex items-center justify-between gap-2"
            >
              <div className="flex items-center gap-2 min-w-0">
                <CheckGlyph className="w-4 h-4 text-accent-amber shrink-0" />
                <span className="truncate font-mono">{exportedPath}</span>
              </div>
              {isDesktopApp() && (
                <button
                  type="button"
                  onClick={() => void revealInFolder(exportedPath)}
                  className="min-h-[44px] lg:min-h-[28px] px-2.5 rounded bg-studio-raised border border-studio-border text-ink-primary text-xs font-medium flex items-center gap-1.5 shrink-0 hover:bg-[#30302C]"
                >
                  <FolderTrayGlyph className="w-3.5 h-3.5" />
                  Reveal
                </button>
              )}
            </div>
          )}
        </div>

        {/* Footer */}
        <div className="px-5 py-3.5 border-t border-studio-rule bg-studio-canvas flex items-center justify-end gap-2">
          <button
            type="button"
            onClick={onClose}
            className="min-h-[44px] lg:min-h-[32px] px-4 rounded bg-studio-raised hover:bg-[#30302C] border border-studio-border text-xs font-medium text-ink-primary transition-colors duration-100"
          >
            Close
          </button>
          <button
            type="button"
            onClick={handleExport}
            disabled={exporting || !masterAnalysis}
            className="min-h-[44px] lg:min-h-[32px] px-4 rounded bg-accent-amber hover:bg-accent-amberHover active:bg-ink-primary text-studio-canvas text-xs font-semibold flex items-center gap-1.5 disabled:opacity-40 transition-colors duration-100"
          >
            <ExportTrayGlyph className="w-3.5 h-3.5" />
            {exporting ? `Exporting ${selectedFmt.label}...` : `Export ${selectedFmt.label}`}
          </button>
        </div>
      </div>
    </div>
  );
};
