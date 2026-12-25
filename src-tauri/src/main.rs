// Prevents additional console window on Windows in release
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod dsp;

use std::collections::BTreeMap;
use std::path::Path;
use std::process::Command;
use std::sync::{Arc, Mutex};
use std::time::Instant;

use serde::Serialize;
use tauri::{ipc::Response, Manager, RunEvent, State, WindowEvent};

use dsp::analyzer::analyze_audio;
use dsp::assistant::{
    compute_assistant_settings, default_mastering_params, find_preset, genre_presets,
};
use dsp::audio_io::{
    afconvert_available, encode_wav_bytes, load_audio, save_audio, SUPPORTED_IMPORT_EXTS,
};
use dsp::processor::process_master;
use dsp::stems::{
    auto_balance_stems_to_reference, default_stem_strip, mix_stems, split_stems_dsp,
};
use dsp::{
    round_n, ABGains, AssistantInsight, GenrePreset, MasteringParams, StemStrip, StereoAudio,
    TrackAnalysis, EPS, STEM_NAMES,
};

struct SessionState {
    sr: u32,
    target_audio: Option<StereoAudio>,
    target_name: Option<String>,
    target_analysis: Option<TrackAnalysis>,

    ref_audio: Option<StereoAudio>,
    ref_name: Option<String>,
    ref_analysis: Option<TrackAnalysis>,
    ref_preset_id: Option<String>,

    stems: BTreeMap<String, StereoAudio>,
    stem_names_map: BTreeMap<String, String>,
    stem_strips: BTreeMap<String, StemStrip>,
    stem_mode: bool,
    stem_mix_audio: Option<StereoAudio>,

    params: MasteringParams,
    master_audio: Option<StereoAudio>,
    master_analysis: Option<TrackAnalysis>,
    insights: Vec<AssistantInsight>,

    // Cached in-memory preview WAV buffers (zero disk I/O for instant Web Audio A/B)
    preview_target: Option<Vec<u8>>,
    preview_reference: Option<Vec<u8>>,
    preview_master: Option<Vec<u8>>,
    audio_version: u64,
}

impl Default for SessionState {
    fn default() -> Self {
        Self {
            sr: 44100,
            target_audio: None,
            target_name: None,
            target_analysis: None,
            ref_audio: None,
            ref_name: Some("Modern Pop".into()),
            ref_analysis: None,
            ref_preset_id: Some("modern_pop".into()),
            stems: BTreeMap::new(),
            stem_names_map: BTreeMap::new(),
            stem_strips: BTreeMap::new(),
            stem_mode: false,
            stem_mix_audio: None,
            params: default_mastering_params(),
            master_audio: None,
            master_analysis: None,
            insights: Vec::new(),
            preview_target: None,
            preview_reference: None,
            preview_master: None,
            audio_version: 0,
        }
    }
}

impl SessionState {
    fn active_input_audio(&self) -> Result<StereoAudio, String> {
        if self.stem_mode {
            if let Some(mix) = &self.stem_mix_audio {
                return Ok(mix.clone());
            }
        }
        self.target_audio
            .clone()
            .ok_or_else(|| "No input song or stems loaded.".to_string())
    }

    fn active_ref_analysis(&self) -> (TrackAnalysis, String) {
        if let Some(ra) = &self.ref_analysis {
            return (
                ra.clone(),
                self.ref_name
                    .clone()
                    .unwrap_or_else(|| "Reference Track".into()),
            );
        }
        let preset_id = self.ref_preset_id.as_deref().unwrap_or("modern_pop");
        let preset = find_preset(preset_id).unwrap_or_else(|| genre_presets().remove(0));
        let label = preset.name.clone();
        (preset.to_analysis(), label)
    }

    fn compute_ab_gains(&self) -> ABGains {
        compute_safe_ab_gains(
            self.master_analysis.as_ref(),
            self.target_analysis.as_ref(),
            self.ref_analysis.as_ref(),
        )
    }
}

/// Compute loudness-matched A/B/Reference playback gains without ever boosting any source
/// past -0.5 dBTP headroom (prevents Web Audio DAC clipping when matching quiet originals to loud masters).
pub(crate) fn compute_safe_ab_gains(
    master: Option<&TrackAnalysis>,
    target: Option<&TrackAnalysis>,
    reference: Option<&TrackAnalysis>,
) -> ABGains {
    let Some(ma) = master else {
        return ABGains {
            master_db: 0.0,
            target_db: 0.0,
            reference_db: 0.0,
        };
    };

    let m_lufs = ma.integrated_lufs;
    let m_pk = ma.true_peak_dbtp.or(ma.sample_peak_dbfs).unwrap_or(0.0);
    let m_raw = 0.0_f64;

    let (t_raw, t_out_pk) = if let Some(ta) = target {
        let off = (m_lufs - ta.integrated_lufs).clamp(-18.0, 18.0);
        let pk = ta.true_peak_dbtp.or(ta.sample_peak_dbfs).unwrap_or(0.0);
        (off, Some(pk + off))
    } else {
        (0.0, None)
    };

    let (r_raw, r_out_pk) = if let Some(ra) = reference {
        let off = (m_lufs - ra.integrated_lufs).clamp(-18.0, 18.0);
        let pk = ra.true_peak_dbtp.or(ra.sample_peak_dbfs).unwrap_or(0.0);
        (off, Some(pk + off))
    } else {
        (0.0, None)
    };

    let mut max_out_pk = m_pk + m_raw;
    if let Some(p) = t_out_pk {
        max_out_pk = max_out_pk.max(p);
    }
    if let Some(p) = r_out_pk {
        max_out_pk = max_out_pk.max(p);
    }

    let safe_headroom_db = -0.5;
    let shift = (max_out_pk - safe_headroom_db).max(0.0);

    ABGains {
        master_db: round_n((m_raw - shift).clamp(-24.0, 12.0), 2),
        target_db: round_n((t_raw - shift).clamp(-24.0, 12.0), 2),
        reference_db: round_n((r_raw - shift).clamp(-24.0, 12.0), 2),
    }
}

struct AppState(Arc<Mutex<SessionState>>);

// ---------- IPC Response Structs ----------

#[derive(Serialize)]
struct HealthResponse {
    status: String,
    engine: String,
    demucs_available: bool,
    afconvert_available: bool,
    supported_extensions: Vec<String>,
}

#[derive(Serialize)]
struct PresetsResponse {
    presets: Vec<GenrePreset>,
}

#[derive(Serialize)]
struct LoadTrackResponse {
    role: String,
    name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    analysis: Option<TrackAnalysis>,
    #[serde(skip_serializing_if = "Option::is_none")]
    stem: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    stem_analysis: Option<TrackAnalysis>,
    #[serde(skip_serializing_if = "Option::is_none")]
    mix_analysis: Option<TrackAnalysis>,
    #[serde(skip_serializing_if = "Option::is_none")]
    strips: Option<BTreeMap<String, StemStrip>>,
    audio_version: u64,
}

#[derive(Serialize)]
struct PresetSelectResponse {
    preset: GenrePreset,
    name: String,
}

#[derive(Serialize)]
struct ProcMeta {
    maximizer_drive_db: f64,
}

#[derive(Serialize)]
struct AssistantResponse {
    params: MasteringParams,
    insights: Vec<AssistantInsight>,
    master_analysis: TrackAnalysis,
    target_analysis: TrackAnalysis,
    ref_analysis: TrackAnalysis,
    ab_gains: ABGains,
    proc_meta: ProcMeta,
    process_time_ms: f64,
    audio_version: u64,
}

#[derive(Serialize)]
struct ProcessResponse {
    params: MasteringParams,
    master_analysis: TrackAnalysis,
    ab_gains: ABGains,
    proc_meta: ProcMeta,
    process_time_ms: f64,
    audio_version: u64,
}

#[derive(Serialize)]
struct SplitStemsResponse {
    engine: String,
    stems: Vec<String>,
    stem_names: BTreeMap<String, String>,
    stem_rms_db: BTreeMap<String, f64>,
    strips: BTreeMap<String, StemStrip>,
    process_time_ms: f64,
}

#[derive(Serialize)]
struct AutoBalanceResponse {
    strips: BTreeMap<String, StemStrip>,
    notes: Vec<String>,
    mix_analysis: TrackAnalysis,
    audio_version: u64,
}

#[derive(Serialize)]
struct StemMixResponse {
    target_analysis: TrackAnalysis,
    #[serde(skip_serializing_if = "Option::is_none")]
    master_analysis: Option<TrackAnalysis>,
    #[serde(skip_serializing_if = "Option::is_none")]
    ab_gains: Option<ABGains>,
    #[serde(skip_serializing_if = "Option::is_none")]
    proc_meta: Option<ProcMeta>,
    process_time_ms: f64,
    audio_version: u64,
}

#[derive(Serialize)]
struct ExportResponse {
    status: String,
    output_path: String,
    format: String,
    size_bytes: u64,
}

// ---------- Tauri Native Commands ----------

#[tauri::command]
fn health() -> HealthResponse {
    HealthResponse {
        status: "ok".into(),
        engine: "Rust Native DSP (64-bit)".into(),
        demucs_available: false,
        afconvert_available: afconvert_available(),
        supported_extensions: SUPPORTED_IMPORT_EXTS
            .iter()
            .map(|s| (*s).to_string())
            .collect(),
    }
}

#[tauri::command]
fn get_presets() -> PresetsResponse {
    PresetsResponse {
        presets: genre_presets(),
    }
}

#[tauri::command]
async fn load_track(
    state: State<'_, AppState>,
    role: String,
    file_path: String,
) -> Result<LoadTrackResponse, String> {
    let shared = state.0.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let path = Path::new(&file_path);
        let display_name = path
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("audio.wav")
            .to_string();

        let target_sr = {
            let guard = shared.lock().map_err(|e| e.to_string())?;
            if role == "target" {
                None
            } else if guard.target_audio.is_some() || !guard.stems.is_empty() {
                Some(guard.sr)
            } else {
                None
            }
        };

        let audio = load_audio(path, target_sr)?;

        if role == "target" {
            let analysis = analyze_audio(&audio, true);
            let wav = encode_wav_bytes(&audio, "wav_16")?;
            let mut guard = shared.lock().map_err(|e| e.to_string())?;
            guard.sr = audio.sr;
            guard.target_audio = Some(audio);
            guard.target_name = Some(display_name.clone());
            guard.target_analysis = Some(analysis.clone());
            guard.stem_mode = false;
            guard.preview_target = Some(wav);
            guard.master_audio = None;
            guard.master_analysis = None;
            guard.preview_master = None;
            guard.audio_version += 1;

            return Ok(LoadTrackResponse {
                role,
                name: display_name,
                analysis: Some(analysis),
                stem: None,
                stem_analysis: None,
                mix_analysis: None,
                strips: None,
                audio_version: guard.audio_version,
            });
        }

        if role == "reference" {
            let analysis = analyze_audio(&audio, true);
            let wav = encode_wav_bytes(&audio, "wav_16")?;
            let mut guard = shared.lock().map_err(|e| e.to_string())?;
            if guard.target_audio.is_none() {
                guard.sr = audio.sr;
            }
            guard.ref_audio = Some(audio);
            guard.ref_name = Some(display_name.clone());
            guard.ref_preset_id = None;
            guard.ref_analysis = Some(analysis.clone());
            guard.preview_reference = Some(wav);
            guard.audio_version += 1;

            return Ok(LoadTrackResponse {
                role,
                name: display_name,
                analysis: Some(analysis),
                stem: None,
                stem_analysis: None,
                mix_analysis: None,
                strips: None,
                audio_version: guard.audio_version,
            });
        }

        if let Some(stem_key_ref) = role.strip_prefix("stem_") {
            let stem_key = stem_key_ref.to_string();
            if !STEM_NAMES.contains(&stem_key.as_str()) {
                return Err(format!("Unknown stem slot: {stem_key}"));
            }
            let stem_analysis = analyze_audio(&audio, false);
            let (stems_snapshot, strips_snapshot, sr) = {
                let mut guard = shared.lock().map_err(|e| e.to_string())?;
                if guard.stems.is_empty() && guard.target_audio.is_none() {
                    guard.sr = audio.sr;
                }
                guard.stems.insert(stem_key.clone(), audio);
                guard
                    .stem_names_map
                    .insert(stem_key.clone(), display_name.clone());
                guard
                    .stem_strips
                    .entry(stem_key.clone())
                    .or_insert_with(|| default_stem_strip(&stem_key));
                guard.stem_mode = true;
                (guard.stems.clone(), guard.stem_strips.clone(), guard.sr)
            };

            let mix = mix_stems(&stems_snapshot, sr, &strips_snapshot)?;
            let mix_analysis = analyze_audio(&mix, true);
            let wav = encode_wav_bytes(&mix, "wav_16")?;

            let mut guard = shared.lock().map_err(|e| e.to_string())?;
            guard.stem_mix_audio = Some(mix);
            guard.target_analysis = Some(mix_analysis.clone());
            guard.preview_target = Some(wav);
            guard.audio_version += 1;

            return Ok(LoadTrackResponse {
                role,
                name: display_name,
                analysis: None,
                stem: Some(stem_key),
                stem_analysis: Some(stem_analysis),
                mix_analysis: Some(mix_analysis),
                strips: Some(guard.stem_strips.clone()),
                audio_version: guard.audio_version,
            });
        }

        Err(format!("Invalid track role: {role}"))
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
fn select_preset(state: State<'_, AppState>, preset_id: String) -> Result<PresetSelectResponse, String> {
    let preset = find_preset(&preset_id).ok_or_else(|| format!("Unknown preset: {preset_id}"))?;
    let mut guard = state.0.lock().map_err(|e| e.to_string())?;
    guard.ref_audio = None;
    guard.ref_name = Some(preset.name.clone());
    guard.ref_analysis = None;
    guard.preview_reference = None;
    guard.ref_preset_id = Some(preset_id);
    Ok(PresetSelectResponse {
        name: preset.name.clone(),
        preset,
    })
}

#[tauri::command]
async fn run_assistant(state: State<'_, AppState>) -> Result<AssistantResponse, String> {
    let shared = state.0.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let t0 = Instant::now();
        let (inp, target_analysis_opt, ref_analysis, ref_label) = {
            let guard = shared.lock().map_err(|e| e.to_string())?;
            let inp = guard.active_input_audio()?;
            let (ra, rl) = guard.active_ref_analysis();
            (inp, guard.target_analysis.clone(), ra, rl)
        };

        let target_analysis = target_analysis_opt.unwrap_or_else(|| analyze_audio(&inp, true));
        let (params, insights) =
            compute_assistant_settings(&target_analysis, &ref_analysis, &ref_label);
        let (mastered, max_drive) = process_master(&inp, &params);
        let master_analysis = analyze_audio(&mastered, true);
        let wav = encode_wav_bytes(&mastered, "wav_16")?;

        let (ab_gains, audio_version) = {
            let mut guard = shared.lock().map_err(|e| e.to_string())?;
            guard.target_analysis = Some(target_analysis.clone());
            guard.params = params.clone();
            guard.insights = insights.clone();
            guard.master_audio = Some(mastered);
            guard.master_analysis = Some(master_analysis.clone());
            guard.preview_master = Some(wav);
            guard.audio_version += 1;
            (guard.compute_ab_gains(), guard.audio_version)
        };

        let elapsed_ms = round_n(t0.elapsed().as_secs_f64() * 1000.0, 1);
        Ok(AssistantResponse {
            params,
            insights,
            master_analysis,
            target_analysis,
            ref_analysis,
            ab_gains,
            proc_meta: ProcMeta {
                maximizer_drive_db: max_drive,
            },
            process_time_ms: elapsed_ms,
            audio_version,
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
async fn process_master_cmd(
    state: State<'_, AppState>,
    params: MasteringParams,
    use_stems: Option<bool>,
) -> Result<ProcessResponse, String> {
    let shared = state.0.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let t0 = Instant::now();
        let inp = {
            let mut guard = shared.lock().map_err(|e| e.to_string())?;
            if let Some(us) = use_stems {
                guard.stem_mode = us && !guard.stems.is_empty();
            }
            guard.active_input_audio()?
        };

        let (mastered, max_drive) = process_master(&inp, &params);
        let master_analysis = analyze_audio(&mastered, true);
        let wav = encode_wav_bytes(&mastered, "wav_16")?;

        let (ab_gains, audio_version) = {
            let mut guard = shared.lock().map_err(|e| e.to_string())?;
            guard.params = params.clone();
            guard.master_audio = Some(mastered);
            guard.master_analysis = Some(master_analysis.clone());
            guard.preview_master = Some(wav);
            guard.audio_version += 1;
            (guard.compute_ab_gains(), guard.audio_version)
        };

        let elapsed_ms = round_n(t0.elapsed().as_secs_f64() * 1000.0, 1);
        Ok(ProcessResponse {
            params,
            master_analysis,
            ab_gains,
            proc_meta: ProcMeta {
                maximizer_drive_db: max_drive,
            },
            process_time_ms: elapsed_ms,
            audio_version,
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
async fn split_stems(state: State<'_, AppState>) -> Result<SplitStemsResponse, String> {
    let shared = state.0.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let t0 = Instant::now();
        let target = {
            let guard = shared.lock().map_err(|e| e.to_string())?;
            guard
                .target_audio
                .clone()
                .ok_or_else(|| "Load a target song first before splitting stems.".to_string())?
        };

        let stems = split_stems_dsp(&target);
        let mut stem_names = BTreeMap::new();
        let mut stem_rms_db = BTreeMap::new();
        let mut strips = BTreeMap::new();

        for (k, arr) in &stems {
            let cap = format!("{}{}", &k[..1].to_uppercase(), &k[1..]);
            stem_names.insert(k.clone(), format!("{cap} (Rust DSP)"));
            let n = (2 * arr.len().max(1)) as f64;
            let sq: f64 = arr
                .left
                .iter()
                .zip(arr.right.iter())
                .map(|(l, r)| l * l + r * r)
                .sum();
            let rms = (sq / n + EPS).sqrt();
            stem_rms_db.insert(k.clone(), round_n(20.0 * rms.log10(), 1));
            strips.insert(k.clone(), default_stem_strip(k));
        }

        let mix = mix_stems(&stems, target.sr, &strips)?;
        {
            let mut guard = shared.lock().map_err(|e| e.to_string())?;
            guard.stems = stems;
            guard.stem_names_map = stem_names.clone();
            guard.stem_strips = strips.clone();
            guard.stem_mode = true;
            guard.stem_mix_audio = Some(mix);
        }

        Ok(SplitStemsResponse {
            engine: "dsp".into(),
            stems: STEM_NAMES.iter().map(|s| (*s).to_string()).collect(),
            stem_names,
            stem_rms_db,
            strips,
            process_time_ms: round_n(t0.elapsed().as_secs_f64() * 1000.0, 1),
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
async fn auto_balance_stems(state: State<'_, AppState>) -> Result<AutoBalanceResponse, String> {
    let shared = state.0.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let (stems, sr, ref_analysis) = {
            let guard = shared.lock().map_err(|e| e.to_string())?;
            if guard.stems.is_empty() {
                return Err("No stems loaded or separated yet.".into());
            }
            let (ra, _) = guard.active_ref_analysis();
            (guard.stems.clone(), guard.sr, ra)
        };

        let (strips, notes) = auto_balance_stems_to_reference(&stems, sr, &ref_analysis)?;
        let mix = mix_stems(&stems, sr, &strips)?;
        let mix_analysis = analyze_audio(&mix, true);
        let wav = encode_wav_bytes(&mix, "wav_16")?;

        let audio_version = {
            let mut guard = shared.lock().map_err(|e| e.to_string())?;
            guard.stem_strips = strips.clone();
            guard.stem_mode = true;
            guard.stem_mix_audio = Some(mix);
            guard.target_analysis = Some(mix_analysis.clone());
            guard.preview_target = Some(wav);
            guard.audio_version += 1;
            guard.audio_version
        };

        Ok(AutoBalanceResponse {
            strips,
            notes,
            mix_analysis,
            audio_version,
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
async fn render_stem_mix(
    state: State<'_, AppState>,
    strips: BTreeMap<String, StemStrip>,
    run_master: bool,
    params: Option<MasteringParams>,
) -> Result<StemMixResponse, String> {
    let shared = state.0.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let t0 = Instant::now();
        let (stems, sr, current_params) = {
            let guard = shared.lock().map_err(|e| e.to_string())?;
            if guard.stems.is_empty() {
                return Err("No stems loaded.".into());
            }
            (guard.stems.clone(), guard.sr, guard.params.clone())
        };

        let mix = mix_stems(&stems, sr, &strips)?;
        let target_analysis = analyze_audio(&mix, true);
        let target_wav = encode_wav_bytes(&mix, "wav_16")?;

        let (master_opt, master_an_opt, master_wav_opt, proc_meta_opt, used_params) =
            if run_master {
                let p = params.unwrap_or(current_params);
                let (m, drive) = process_master(&mix, &p);
                let ma = analyze_audio(&m, true);
                let mw = encode_wav_bytes(&m, "wav_16")?;
                (
                    Some(m),
                    Some(ma),
                    Some(mw),
                    Some(ProcMeta {
                        maximizer_drive_db: drive,
                    }),
                    Some(p),
                )
            } else {
                (None, None, None, None, None)
            };

        let (ab_gains, audio_version) = {
            let mut guard = shared.lock().map_err(|e| e.to_string())?;
            guard.stem_strips = strips;
            guard.stem_mode = true;
            guard.stem_mix_audio = Some(mix);
            guard.target_analysis = Some(target_analysis.clone());
            guard.preview_target = Some(target_wav);
            if let Some(p) = used_params {
                guard.params = p;
            }
            if let Some(m) = master_opt {
                guard.master_audio = Some(m);
            }
            if let Some(ma) = &master_an_opt {
                guard.master_analysis = Some(ma.clone());
            }
            if let Some(mw) = master_wav_opt {
                guard.preview_master = Some(mw);
            }
            guard.audio_version += 1;
            let ab = if master_an_opt.is_some() {
                Some(guard.compute_ab_gains())
            } else {
                None
            };
            (ab, guard.audio_version)
        };

        Ok(StemMixResponse {
            target_analysis,
            master_analysis: master_an_opt,
            ab_gains,
            proc_meta: proc_meta_opt,
            process_time_ms: round_n(t0.elapsed().as_secs_f64() * 1000.0, 1),
            audio_version,
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

/// Stream preview WAV bytes directly from Rust RAM to Web Audio API via Tauri v2 raw binary IPC.
#[tauri::command]
fn get_audio_preview(state: State<'_, AppState>, kind: String) -> Result<Response, String> {
    let guard = state.0.lock().map_err(|e| e.to_string())?;
    let bytes = match kind.as_str() {
        "target" => guard.preview_target.clone(),
        "reference" => guard.preview_reference.clone(),
        "master" => guard.preview_master.clone(),
        _ => return Err(format!("Invalid preview audio kind: {kind}")),
    };
    match bytes {
        Some(b) => Ok(Response::new(b)),
        None => Err(format!("Preview audio '{kind}' not ready.")),
    }
}

#[tauri::command]
async fn export_master(
    state: State<'_, AppState>,
    output_path: String,
    format: String,
) -> Result<ExportResponse, String> {
    let shared = state.0.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let master = {
            let guard = shared.lock().map_err(|e| e.to_string())?;
            guard
                .master_audio
                .clone()
                .ok_or_else(|| "No mastered output to export yet.".to_string())?
        };
        let size_bytes = save_audio(&master, Path::new(&output_path), &format)?;
        Ok(ExportResponse {
            status: "exported".into(),
            output_path,
            format,
            size_bytes,
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
fn reveal_in_folder(path: String) -> Result<(), String> {
    #[cfg(target_os = "macos")]
    {
        Command::new("open")
            .args(["-R", &path])
            .spawn()
            .map_err(|e| e.to_string())?;
    }
    #[cfg(target_os = "windows")]
    {
        Command::new("explorer")
            .args(["/select,", &path])
            .spawn()
            .map_err(|e| e.to_string())?;
    }
    #[cfg(target_os = "linux")]
    {
        let parent = Path::new(&path)
            .parent()
            .map(|p| p.to_string_lossy().to_string())
            .unwrap_or(path);
        Command::new("xdg-open")
            .arg(parent)
            .spawn()
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}

fn main() {
    let app = tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .manage(AppState(Arc::new(Mutex::new(SessionState::default()))))
        .on_window_event(|window, event| match event {
            WindowEvent::CloseRequested { .. } | WindowEvent::Destroyed => {
                window.app_handle().exit(0);
            }
            _ => {}
        })
        .invoke_handler(tauri::generate_handler![
            health,
            get_presets,
            load_track,
            select_preset,
            run_assistant,
            process_master_cmd,
            split_stems,
            auto_balance_stems,
            render_stem_mix,
            get_audio_preview,
            export_master,
            reveal_in_folder
        ])
        .build(tauri::generate_context!())
        .expect("error while building AuraMaster Tauri application");

    app.run(|_app_handle, event| {
        if let RunEvent::Exit = event {
            std::process::exit(0);
        }
    });
}
