import React from 'react';

interface IconProps {
  className?: string;
}

/**
 * Minimal geometric SVG glyphs for transport and file actions (R-04).
 * All glyphs default to aria-hidden="true" so controls rely on visible text or aria-label (R-39).
 */

export const PlayGlyph: React.FC<IconProps> = ({ className = 'w-4 h-4' }) => (
  <svg viewBox="0 0 16 16" fill="currentColor" aria-hidden="true" className={className}>
    <path d="M4 2.5L13.5 8L4 13.5V2.5Z" />
  </svg>
);

export const PauseGlyph: React.FC<IconProps> = ({ className = 'w-4 h-4' }) => (
  <svg viewBox="0 0 16 16" fill="currentColor" aria-hidden="true" className={className}>
    <rect x="3.5" y="2.5" width="3.2" height="11" rx="0.5" />
    <rect x="9.3" y="2.5" width="3.2" height="11" rx="0.5" />
  </svg>
);

export const ReturnStartGlyph: React.FC<IconProps> = ({ className = 'w-4 h-4' }) => (
  <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.5" aria-hidden="true" className={className}>
    <line x1="3.5" y1="3" x2="3.5" y2="13" />
    <path d="M12.5 3.5L6.5 8L12.5 12.5V3.5Z" fill="currentColor" stroke="none" />
  </svg>
);

export const LoopGlyph: React.FC<IconProps> = ({ className = 'w-4 h-4' }) => (
  <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="square" aria-hidden="true" className={className}>
    <path d="M3 6.5V4.5H12.5" />
    <path d="M10.5 2.5L13 4.5L10.5 6.5" />
    <path d="M13 9.5V11.5H3.5" />
    <path d="M5.5 9.5L3 11.5L5.5 13.5" />
  </svg>
);

export const SpeakerGlyph: React.FC<IconProps> = ({ className = 'w-4 h-4' }) => (
  <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="square" aria-hidden="true" className={className}>
    <path d="M2.5 6H5.5L9 3V13L5.5 10H2.5V6Z" />
    <path d="M11.5 5.5C12.7 6.7 12.7 9.3 11.5 10.5" />
  </svg>
);

export const FolderTrayGlyph: React.FC<IconProps> = ({ className = 'w-4 h-4' }) => (
  <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="square" aria-hidden="true" className={className}>
    <path d="M2 4H6.2L7.5 5.5H14V12.5H2V4Z" />
  </svg>
);

export const ExportTrayGlyph: React.FC<IconProps> = ({ className = 'w-4 h-4' }) => (
  <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="square" aria-hidden="true" className={className}>
    <line x1="8" y1="2.5" x2="8" y2="10" />
    <path d="M5 7.2L8 10.2L11 7.2" />
    <path d="M2.5 10.5V13.2H13.5V10.5" />
  </svg>
);

export const CloseGlyph: React.FC<IconProps> = ({ className = 'w-4 h-4' }) => (
  <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="square" aria-hidden="true" className={className}>
    <line x1="3.5" y1="3.5" x2="12.5" y2="12.5" />
    <line x1="12.5" y1="3.5" x2="3.5" y2="12.5" />
  </svg>
);

export const CheckGlyph: React.FC<IconProps> = ({ className = 'w-4 h-4' }) => (
  <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="square" aria-hidden="true" className={className}>
    <path d="M3 8.5L6.5 11.8L13 4.5" />
  </svg>
);
