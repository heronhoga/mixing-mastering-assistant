/**
 * Pure-Rust Tauri v2 IPC API Client.
 * Calls native compiled Rust DSP commands directly via Tauri IPC (zero HTTP server, zero Python).
 */

import { invoke } from '@tauri-apps/api/core';
import type {
  ABGains,
  AssistantInsight,
  BackendHealth,
  ExportFormat,
  GenrePreset,
  MasteringParams,
  StemName,
  StemStrip,
  TrackAnalysis,
} from './types';

export const api = {
  health: () => invoke<BackendHealth>('health'),

  getPresets: () => invoke<{ presets: GenrePreset[] }>('get_presets'),

  loadTrackByPath: (role: string, filePath: string) =>
    invoke<{
      role: string;
      name: string;
      analysis?: TrackAnalysis;
      stem?: StemName;
      stem_analysis?: TrackAnalysis;
      mix_analysis?: TrackAnalysis;
      strips?: Record<StemName, StemStrip>;
      audio_version: number;
    }>('load_track', { role, filePath }),

  selectPreset: (presetId: string) =>
    invoke<{ preset: GenrePreset; name: string }>('select_preset', { presetId }),

  runAssistant: () =>
    invoke<{
      params: MasteringParams;
      insights: AssistantInsight[];
      master_analysis: TrackAnalysis;
      target_analysis: TrackAnalysis;
      ref_analysis: TrackAnalysis;
      ab_gains: ABGains;
      proc_meta: { maximizer_drive_db: number };
      process_time_ms: number;
      audio_version: number;
    }>('run_assistant'),

  processMaster: (params: MasteringParams, useStems?: boolean) =>
    invoke<{
      params: MasteringParams;
      master_analysis: TrackAnalysis;
      ab_gains: ABGains;
      proc_meta: { maximizer_drive_db: number };
      process_time_ms: number;
      audio_version: number;
    }>('process_master_cmd', { params, useStems }),

  splitStems: () =>
    invoke<{
      engine: string;
      stems: StemName[];
      stem_names: Record<StemName, string>;
      stem_rms_db: Record<StemName, number>;
      strips: Record<StemName, StemStrip>;
      process_time_ms: number;
    }>('split_stems'),

  autoBalanceStems: () =>
    invoke<{
      strips: Record<StemName, StemStrip>;
      notes: string[];
      mix_analysis: TrackAnalysis;
      audio_version: number;
    }>('auto_balance_stems'),

  renderStemMix: (strips: Record<StemName, StemStrip>, runMaster: boolean, params?: MasteringParams) =>
    invoke<{
      target_analysis: TrackAnalysis;
      master_analysis?: TrackAnalysis;
      ab_gains?: ABGains;
      process_time_ms: number;
      audio_version: number;
    }>('render_stem_mix', { strips, runMaster, params }),

  getAudioPreview: (kind: 'target' | 'reference' | 'master') =>
    invoke<ArrayBuffer>('get_audio_preview', { kind }),

  exportMaster: (outputPath: string, format: ExportFormat) =>
    invoke<{
      status: string;
      output_path: string;
      format: string;
      size_bytes: number;
    }>('export_master', { outputPath, format }),
};
