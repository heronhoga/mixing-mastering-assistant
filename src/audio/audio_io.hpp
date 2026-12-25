#pragma once

#include "../dsp/types.hpp"
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace auramaster::audio {

enum class ExportFormat {
    Wav,
    Flac,
    Aiff,
    Alac,
    Aac,
    Caf,
};

enum class BitDepth {
    Int16 = 16,
    Int24 = 24,
    Int32 = 32,
    Float32 = 33,
};

enum class DitherMode {
    None,
    Tpdf,
};

struct ExportOptions {
    ExportFormat format = ExportFormat::Wav;
    BitDepth bit_depth = BitDepth::Int24;
    uint32_t bitrate_kbps = 256; // AAC only: 128, 192, 256, 320
    uint32_t sample_rate = 0;    // 0 = keep source sample rate
    DitherMode dither = DitherMode::Tpdf;
    bool mono_downmix = false;
};

std::string export_format_extension(ExportFormat fmt);
std::string export_format_name(ExportFormat fmt);
std::string bit_depth_label(BitDepth bd);
std::vector<BitDepth> supported_bit_depths(ExportFormat fmt);
std::vector<uint32_t> supported_sample_rates(ExportFormat fmt);
bool format_supports_dither(const ExportOptions& opts);
uint64_t estimate_export_bytes(double duration_sec, uint32_t source_sr, const ExportOptions& opts);

bool afconvert_available();

dsp::StereoAudio resample_audio(const dsp::StereoAudio& audio, uint32_t target_sr);

/// Decodes WAV, FLAC, MP3, M4A, AAC, ALAC, AIFF, CAF, MP4 via macOS AudioToolbox ExtAudioFile.
dsp::StereoAudio load_audio(const std::string& path, std::optional<uint32_t> target_sr = std::nullopt);

/// Exports mastered audio with detailed format, bit-depth, sample-rate, dither, and channel options.
/// Returns written file size in bytes.
uint64_t save_audio(const dsp::StereoAudio& audio, const std::string& out_path, const ExportOptions& opts);

/// Convenience string-format overload ("wav_24", "wav_16", "wav_32f", "flac", "m4a").
uint64_t save_audio(const dsp::StereoAudio& audio, const std::string& out_path, const std::string& fmt);

} // namespace auramaster::audio
