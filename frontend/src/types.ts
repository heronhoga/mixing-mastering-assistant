export type BandName = 'low' | 'low_mid' | 'high_mid' | 'high';
export type StemName = 'vocals' | 'drums' | 'bass' | 'other';
export type ABSource = 'master' | 'target' | 'reference';
export type ExportFormat = 'wav_24' | 'wav_16' | 'wav_32f' | 'flac' | 'm4a';

export interface BandMetrics {
  label?: string;
  rms_db?: number;
  peak_db?: number;
  crest_db: number;
  stereo_width: number;
  phase_correlation: number;
  relative_db: number;
}

export interface SpectrumData {
  freqs_hz: number[];
  relative_db: number[];
  absolute_db?: number[];
}

export interface TrackAnalysis {
  sample_rate?: number;
  duration_sec?: number;
  integrated_lufs: number;
  short_term_max_lufs?: number;
  loudness_range_lra?: number;
  true_peak_dbtp?: number;
  sample_peak_dbfs?: number;
  rms_dbfs?: number;
  crest_factor_db: number;
  stereo_width: number;
  phase_correlation: number;
  spectrum: SpectrumData;
  bands: Record<BandName, BandMetrics>;
  waveform?: number[];
}

export interface GenrePreset extends TrackAnalysis {
  id: string;
  name: string;
  description: string;
}

export interface MasteringParams {
  match_eq: {
    enabled: boolean;
    amount: number;
    smoothing: number;
    low_cut_hz: number;
    phase_mode: 'minimum' | 'linear';
    curve_db: number[];
    low_trim_db: number;
    low_mid_trim_db: number;
    high_mid_trim_db: number;
    high_trim_db: number;
  };
  dynamics: {
    enabled: boolean;
    amount: number;
    punch: number;
    band_drive: Record<BandName, number>;
  };
  imager: {
    enabled: boolean;
    amount: number;
    mono_bass_hz: number;
    band_width: Record<BandName, number>;
  };
  exciter: {
    enabled: boolean;
    amount: number;
    mode: 'tape' | 'tube' | 'crisp';
  };
  maximizer: {
    enabled: boolean;
    target_lufs: number;
    ceiling_dbtp: number;
    release_ms: number;
    soft_clip: number;
  };
}

export interface AssistantInsight {
  module: string;
  message: string;
}

export interface ABGains {
  master_db: number;
  target_db: number;
  reference_db: number;
}

export interface StemStrip {
  name: StemName;
  gain_db: number;
  pan: number;
  low_db: number;
  mid_db: number;
  high_db: number;
  comp: number;
  mute: boolean;
  solo: boolean;
}

export interface BackendHealth {
  status: string;
  engine?: string;
  demucs_available: boolean;
  afconvert_available: boolean;
  supported_extensions: string[];
}
