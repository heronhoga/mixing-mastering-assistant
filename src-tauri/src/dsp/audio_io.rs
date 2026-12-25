//! Pure-Rust audio decoding (Symphonia: WAV/FLAC/MP3/M4A/AAC/ALAC/AIFF/OGG),
//! Lanczos-3 resampling, in-memory WAV encoding for zero-disk previews,
//! and studio master export (WAV 24/16-dithered/32f, FLAC 24-bit, M4A AAC).

use std::f64::consts::PI;
use std::fs::File;
use std::io::Cursor;
use std::path::Path;
use std::process::Command;

use flacenc::bitsink::ByteSink;
use flacenc::component::BitRepr;
use flacenc::error::Verify;
use hound::{SampleFormat, WavSpec, WavWriter};
use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::DecoderOptions;
use symphonia::core::errors::Error as SymError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;

use super::StereoAudio;

pub const SUPPORTED_IMPORT_EXTS: &[&str] = &[
    ".wav", ".wave", ".flac", ".aif", ".aiff", ".ogg", ".mp3", ".m4a", ".aac", ".alac", ".mp4",
    ".caf",
];

pub fn afconvert_available() -> bool {
    Path::new("/usr/bin/afconvert").exists()
}

/// High-quality Lanczos-3 resampler for planar stereo audio.
pub fn resample_audio(audio: &StereoAudio, target_sr: u32) -> StereoAudio {
    if audio.sr == target_sr || audio.is_empty() {
        return audio.clone();
    }
    let ratio = (target_sr as f64) / (audio.sr as f64);
    let out_len = ((audio.len() as f64) * ratio).round().max(1.0) as usize;
    let a = 3.0_f64;

    let resample_ch = |src: &[f64]| -> Vec<f64> {
        let n = src.len() as isize;
        let mut dst = vec![0.0; out_len];
        // Scale kernel when downsampling to prevent aliasing
        let scale = ratio.min(1.0);
        let support = (a / scale).ceil() as isize;
        for (i, sample_out) in dst.iter_mut().enumerate() {
            let center = (i as f64) / ratio;
            let base = center.floor() as isize;
            let mut acc = 0.0;
            let mut wsum = 0.0;
            for k in (base - support)..=(base + support) {
                let idx = k.clamp(0, n - 1) as usize;
                let x = (center - (k as f64)) * scale;
                let w = if x.abs() < 1e-9 {
                    1.0
                } else if x.abs() < a {
                    let px = PI * x;
                    let px_a = px / a;
                    (px.sin() / px) * (px_a.sin() / px_a)
                } else {
                    0.0
                };
                acc += src[idx] * w;
                wsum += w;
            }
            *sample_out = if wsum.abs() > 1e-12 { acc / wsum } else { 0.0 };
        }
        dst
    };

    let (left, right) = rayon::join(|| resample_ch(&audio.left), || resample_ch(&audio.right));
    StereoAudio {
        left,
        right,
        sr: target_sr,
    }
}

fn decode_with_symphonia(path: &Path) -> Result<StereoAudio, String> {
    let file = File::open(path).map_err(|e| format!("Failed to open {}: {e}", path.display()))?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());

    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|s| s.to_str()) {
        hint.with_extension(ext);
    }

    let probed = symphonia::default::get_probe()
        .format(
            &hint,
            mss,
            &FormatOptions::default(),
            &MetadataOptions::default(),
        )
        .map_err(|e| format!("Unsupported or corrupted audio format: {e}"))?;

    let mut format = probed.format;
    let track = format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != symphonia::core::codecs::CODEC_TYPE_NULL)
        .ok_or_else(|| "No playable audio track found in file.".to_string())?;

    let track_id = track.id;
    let codec_params = track.codec_params.clone();
    let sample_rate = codec_params.sample_rate.unwrap_or(44100);

    let mut decoder = symphonia::default::get_codecs()
        .make(&codec_params, &DecoderOptions::default())
        .map_err(|e| format!("Unable to initialize audio decoder: {e}"))?;

    let mut left: Vec<f64> = Vec::new();
    let mut right: Vec<f64> = Vec::new();
    let mut sample_buf: Option<SampleBuffer<f32>> = None;

    loop {
        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(SymError::IoError(err)) if err.kind() == std::io::ErrorKind::UnexpectedEof => break,
            Err(SymError::ResetRequired) => {
                decoder.reset();
                continue;
            }
            Err(_) => break,
        };

        if packet.track_id() != track_id {
            continue;
        }

        match decoder.decode(&packet) {
            Ok(decoded) => {
                let spec = *decoded.spec();
                let ch = spec.channels.count().max(1);
                let frames = decoded.frames();
                let buf = sample_buf.get_or_insert_with(|| {
                    SampleBuffer::<f32>::new(decoded.capacity() as u64, spec)
                });
                if buf.capacity() < frames * ch {
                    *buf = SampleBuffer::<f32>::new(decoded.capacity() as u64, spec);
                }
                buf.copy_interleaved_ref(decoded);
                let samples = buf.samples();
                left.reserve(frames);
                right.reserve(frames);
                if ch == 1 {
                    for &s in samples {
                        let v = if s.is_finite() { s as f64 } else { 0.0 };
                        left.push(v);
                        right.push(v);
                    }
                } else {
                    for frame in samples.chunks_exact(ch) {
                        let l = if frame[0].is_finite() { frame[0] as f64 } else { 0.0 };
                        let r = if frame[1].is_finite() { frame[1] as f64 } else { 0.0 };
                        left.push(l);
                        right.push(r);
                    }
                }
            }
            Err(SymError::DecodeError(_)) => continue,
            Err(_) => break,
        }
    }

    if left.is_empty() {
        return Err("Decoded audio file contained zero samples.".to_string());
    }

    let mut audio = StereoAudio {
        left,
        right,
        sr: sample_rate,
    };
    audio.sanitize();
    Ok(audio)
}

fn decode_via_afconvert(path: &Path) -> Result<StereoAudio, String> {
    if !afconvert_available() {
        return Err(format!("Cannot decode '{}'", path.display()));
    }
    let tmp = std::env::temp_dir().join(format!(
        "auramaster_dec_{}.wav",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    let status = Command::new("/usr/bin/afconvert")
        .args(["-f", "WAVE", "-d", "LEF32"])
        .arg(path)
        .arg(&tmp)
        .status()
        .map_err(|e| format!("afconvert failed: {e}"))?;

    let result = if status.success() && tmp.exists() {
        decode_with_symphonia(&tmp)
    } else {
        Err(format!("afconvert failed to decode '{}'", path.display()))
    };
    let _ = std::fs::remove_file(&tmp);
    result
}

pub fn load_audio(path: &Path, target_sr: Option<u32>) -> Result<StereoAudio, String> {
    if !path.exists() {
        return Err(format!("Audio file not found: {}", path.display()));
    }
    let mut audio = decode_with_symphonia(path).or_else(|e| decode_via_afconvert(path).map_err(|_| e))?;
    if let Some(sr) = target_sr {
        if audio.sr != sr {
            audio = resample_audio(&audio, sr);
        }
    }
    Ok(audio)
}

/// Deterministic xorshift64 PRNG for clean TPDF dithering without external rand crate.
struct XorShift64(u64);
impl XorShift64 {
    fn next_unit(&mut self) -> f64 {
        let mut x = self.0;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.0 = x;
        // Uniform in [-1.0, 1.0]
        ((x >> 11) as f64) * (2.0 / ((1u64 << 53) as f64)) - 1.0
    }
}

/// Encode stereo audio as WAV directly into an in-memory Vec<u8> (used for instant zero-disk Web Audio previews).
pub fn encode_wav_bytes(audio: &StereoAudio, fmt: &str) -> Result<Vec<u8>, String> {
    let mut cursor = Cursor::new(Vec::<u8>::with_capacity(audio.len() * 4 + 128));
    let spec = match fmt {
        "wav_16" => WavSpec {
            channels: 2,
            sample_rate: audio.sr,
            bits_per_sample: 16,
            sample_format: SampleFormat::Int,
        },
        "wav_24" => WavSpec {
            channels: 2,
            sample_rate: audio.sr,
            bits_per_sample: 24,
            sample_format: SampleFormat::Int,
        },
        "wav_32f" => WavSpec {
            channels: 2,
            sample_rate: audio.sr,
            bits_per_sample: 32,
            sample_format: SampleFormat::Float,
        },
        _ => return Err(format!("Unsupported WAV format: {fmt}")),
    };

    {
        let mut writer =
            WavWriter::new(&mut cursor, spec).map_err(|e| format!("WAV writer init failed: {e}"))?;
        let n = audio.len();
        match fmt {
            "wav_16" => {
                let mut rng = XorShift64(0x9E37_79B9_7F4A_7C15);
                let lsb = 1.0 / 32768.0;
                for i in 0..n {
                    let dl = (rng.next_unit() + rng.next_unit()) * 0.5 * lsb;
                    let dr = (rng.next_unit() + rng.next_unit()) * 0.5 * lsb;
                    let l = ((audio.left[i] + dl).clamp(-1.0, 1.0) * 32767.0).round() as i16;
                    let r = ((audio.right[i] + dr).clamp(-1.0, 1.0) * 32767.0).round() as i16;
                    writer.write_sample(l).map_err(|e| e.to_string())?;
                    writer.write_sample(r).map_err(|e| e.to_string())?;
                }
            }
            "wav_24" => {
                let scale = 8_388_607.0_f64;
                for i in 0..n {
                    let l = (audio.left[i].clamp(-1.0, 1.0) * scale).round() as i32;
                    let r = (audio.right[i].clamp(-1.0, 1.0) * scale).round() as i32;
                    writer.write_sample(l).map_err(|e| e.to_string())?;
                    writer.write_sample(r).map_err(|e| e.to_string())?;
                }
            }
            "wav_32f" => {
                for i in 0..n {
                    writer.write_sample(audio.left[i] as f32).map_err(|e| e.to_string())?;
                    writer.write_sample(audio.right[i] as f32).map_err(|e| e.to_string())?;
                }
            }
            _ => unreachable!(),
        }
        writer.finalize().map_err(|e| format!("WAV finalize failed: {e}"))?;
    }

    Ok(cursor.into_inner())
}

fn save_flac_24(audio: &StereoAudio, out_path: &Path) -> Result<u64, String> {
    let n = audio.len();
    let scale = 8_388_607.0_f64;
    let mut interleaved = Vec::<i32>::with_capacity(n * 2);
    for i in 0..n {
        interleaved.push((audio.left[i].clamp(-1.0, 1.0) * scale).round() as i32);
        interleaved.push((audio.right[i].clamp(-1.0, 1.0) * scale).round() as i32);
    }

    let config = flacenc::config::Encoder::default()
        .into_verified()
        .map_err(|(_, e)| format!("FLAC config error: {e:?}"))?;
    let source = flacenc::source::MemSource::from_samples(&interleaved, 2, 24, audio.sr as usize);
    let mut flac_stream = flacenc::encode_with_fixed_block_size(&config, source, config.block_size)
        .map_err(|e| format!("FLAC encode failed: {e:?}"))?;
    // RFC 9639 §8.2: min_block_size excludes the final shorter block so fixed-blocksize
    // streams keep min_block_size == max_block_size (required by CoreAudio & Symphonia).
    let _ = flac_stream
        .stream_info_mut()
        .set_block_sizes(config.block_size, config.block_size);

    let mut sink = ByteSink::new();
    flac_stream
        .write(&mut sink)
        .map_err(|e| format!("FLAC write failed: {e:?}"))?;
    let bytes = sink.as_slice();
    std::fs::write(out_path, bytes).map_err(|e| format!("Failed writing FLAC file: {e}"))?;
    Ok(bytes.len() as u64)
}

pub fn save_audio(audio: &StereoAudio, out_path: &Path, fmt: &str) -> Result<u64, String> {
    if let Some(parent) = out_path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }

    match fmt {
        "wav_24" | "wav_16" | "wav_32f" => {
            let bytes = encode_wav_bytes(audio, fmt)?;
            std::fs::write(out_path, &bytes).map_err(|e| format!("Failed writing WAV: {e}"))?;
            Ok(bytes.len() as u64)
        }
        "flac" => save_flac_24(audio, out_path),
        "m4a" => {
            if !afconvert_available() {
                return Err("M4A export requires macOS afconvert.".to_string());
            }
            let tmp_wav = std::env::temp_dir().join(format!(
                "auramaster_m4a_{}.wav",
                std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map(|d| d.as_nanos())
                    .unwrap_or(0)
            ));
            let wav_bytes = encode_wav_bytes(audio, "wav_24")?;
            std::fs::write(&tmp_wav, &wav_bytes).map_err(|e| e.to_string())?;
            let status = Command::new("/usr/bin/afconvert")
                .args(["-f", "m4af", "-d", "aac", "-b", "256000"])
                .arg(&tmp_wav)
                .arg(out_path)
                .status()
                .map_err(|e| format!("afconvert M4A export failed: {e}"))?;
            let _ = std::fs::remove_file(&tmp_wav);
            if !status.success() || !out_path.exists() {
                return Err("afconvert failed to encode M4A.".to_string());
            }
            Ok(std::fs::metadata(out_path).map(|m| m.len()).unwrap_or(0))
        }
        _ => Err(format!("Unsupported export format: {fmt}")),
    }
}
