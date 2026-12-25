#include "audio_io.hpp"
#include "../dsp/analyzer.hpp"
#include "../dsp/fft.hpp"

#import <AudioToolbox/AudioToolbox.h>
#import <Foundation/Foundation.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <future>
#include <stdexcept>

namespace auramaster::audio {

namespace {

struct XorShift64 {
    uint64_t state;
    explicit XorShift64(uint64_t seed) : state(seed) {}
    double next_unit() {
        uint64_t x = state;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        state = x;
        return static_cast<double>(x >> 11) * (2.0 / static_cast<double>(1ULL << 53)) - 1.0;
    }
};

void write_u16_le(std::vector<uint8_t>& buf, uint16_t v) {
    buf.push_back(static_cast<uint8_t>(v & 0xFF));
    buf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
}

void write_u32_le(std::vector<uint8_t>& buf, uint32_t v) {
    buf.push_back(static_cast<uint8_t>(v & 0xFF));
    buf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
    buf.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
    buf.push_back(static_cast<uint8_t>((v >> 24) & 0xFF));
}

void write_i24_le(std::vector<uint8_t>& buf, int32_t v) {
    buf.push_back(static_cast<uint8_t>(v & 0xFF));
    buf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
    buf.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
}

uint64_t write_wav_file(const dsp::StereoAudio& audio,
                        const std::string& out_path,
                        BitDepth bit_depth,
                        DitherMode dither,
                        bool mono) {
    const size_t n = audio.size();
    uint16_t audio_format = 1; // PCM
    uint16_t bits_per_sample = 24;
    switch (bit_depth) {
        case BitDepth::Int16:   audio_format = 1; bits_per_sample = 16; break;
        case BitDepth::Int24:   audio_format = 1; bits_per_sample = 24; break;
        case BitDepth::Int32:   audio_format = 1; bits_per_sample = 32; break;
        case BitDepth::Float32: audio_format = 3; bits_per_sample = 32; break;
    }

    const uint16_t channels = mono ? 1 : 2;
    const uint16_t bytes_per_sample = bits_per_sample / 8;
    const uint16_t block_align = channels * bytes_per_sample;
    const uint32_t byte_rate = audio.sr * block_align;
    const uint64_t data_bytes_64 = static_cast<uint64_t>(n) * block_align;
    if (data_bytes_64 > 0xFFFFFF00ULL) {
        throw std::runtime_error("WAV file exceeds 4 GB RIFF limit. Use CAF format for very long masters.");
    }
    const uint32_t data_bytes = static_cast<uint32_t>(data_bytes_64);
    const uint32_t riff_size = 36 + data_bytes;

    std::vector<uint8_t> bytes;
    bytes.reserve(44 + data_bytes);

    auto push_tag = [&](const char tag[4]) {
        bytes.insert(bytes.end(), tag, tag + 4);
    };

    push_tag("RIFF");
    write_u32_le(bytes, riff_size);
    push_tag("WAVE");
    push_tag("fmt ");
    write_u32_le(bytes, 16);
    write_u16_le(bytes, audio_format);
    write_u16_le(bytes, channels);
    write_u32_le(bytes, audio.sr);
    write_u32_le(bytes, byte_rate);
    write_u16_le(bytes, block_align);
    write_u16_le(bytes, bits_per_sample);
    push_tag("data");
    write_u32_le(bytes, data_bytes);

    auto emit_sample = [&](double s, XorShift64& rng) {
        switch (bit_depth) {
            case BitDepth::Int16: {
                double d = 0.0;
                if (dither == DitherMode::Tpdf) {
                    constexpr double lsb = 1.0 / 32768.0;
                    d = (rng.next_unit() + rng.next_unit()) * 0.5 * lsb;
                }
                const int16_t q = static_cast<int16_t>(std::llround(std::clamp(s + d, -1.0, 1.0) * 32767.0));
                write_u16_le(bytes, static_cast<uint16_t>(q));
                break;
            }
            case BitDepth::Int24: {
                const int32_t q = static_cast<int32_t>(std::llround(std::clamp(s, -1.0, 1.0) * 8388607.0));
                write_i24_le(bytes, q);
                break;
            }
            case BitDepth::Int32: {
                const int32_t q = static_cast<int32_t>(std::llround(std::clamp(s, -1.0, 1.0) * 2147483647.0));
                write_u32_le(bytes, static_cast<uint32_t>(q));
                break;
            }
            case BitDepth::Float32: {
                const float f = static_cast<float>(s);
                uint32_t u = 0;
                std::memcpy(&u, &f, sizeof(float));
                write_u32_le(bytes, u);
                break;
            }
        }
    };

    XorShift64 rng(0x9E3779B97F4A7C15ULL);
    if (mono) {
        for (size_t i = 0; i < n; ++i) {
            emit_sample(0.5 * (audio.left[i] + audio.right[i]), rng);
        }
    } else {
        for (size_t i = 0; i < n; ++i) {
            emit_sample(audio.left[i], rng);
            emit_sample(audio.right[i], rng);
        }
    }

    std::ofstream ofs(out_path, std::ios::binary | std::ios::trunc);
    if (!ofs) throw std::runtime_error("Failed to open output file for writing: " + out_path);
    ofs.write(reinterpret_cast<const char*>(bytes.data()), static_cast<std::streamsize>(bytes.size()));
    if (!ofs) throw std::runtime_error("Failed writing WAV bytes to: " + out_path);
    return static_cast<uint64_t>(bytes.size());
}

bool run_afconvert(const std::vector<std::string>& args) {
    @autoreleasepool {
        NSTask* task = [[NSTask alloc] init];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/afconvert"];
        NSMutableArray<NSString*>* nsArgs = [NSMutableArray arrayWithCapacity:args.size()];
        for (const auto& a : args) {
            [nsArgs addObject:[NSString stringWithUTF8String:a.c_str()]];
        }
        task.arguments = nsArgs;
        NSError* err = nil;
        if (![task launchAndReturnError:&err]) return false;
        [task waitUntilExit];
        return task.terminationStatus == 0;
    }
}

std::string make_temp_wav_path() {
    const auto now_ns = std::chrono::steady_clock::now().time_since_epoch().count();
    return (std::filesystem::temp_directory_path() /
            ("auramaster_export_" + std::to_string(now_ns) + ".wav")).string();
}

} // namespace

std::string export_format_extension(ExportFormat fmt) {
    switch (fmt) {
        case ExportFormat::Wav:  return "wav";
        case ExportFormat::Flac: return "flac";
        case ExportFormat::Aiff: return "aiff";
        case ExportFormat::Alac: return "m4a";
        case ExportFormat::Aac:  return "m4a";
        case ExportFormat::Caf:  return "caf";
    }
    return "wav";
}

std::string export_format_name(ExportFormat fmt) {
    switch (fmt) {
        case ExportFormat::Wav:  return "WAV";
        case ExportFormat::Flac: return "FLAC";
        case ExportFormat::Aiff: return "AIFF";
        case ExportFormat::Alac: return "ALAC";
        case ExportFormat::Aac:  return "M4A AAC";
        case ExportFormat::Caf:  return "CAF";
    }
    return "WAV";
}

std::string bit_depth_label(BitDepth bd) {
    switch (bd) {
        case BitDepth::Int16:   return "16-bit PCM";
        case BitDepth::Int24:   return "24-bit PCM";
        case BitDepth::Int32:   return "32-bit Int";
        case BitDepth::Float32: return "32-bit Float";
    }
    return "24-bit PCM";
}

std::vector<BitDepth> supported_bit_depths(ExportFormat fmt) {
    switch (fmt) {
        case ExportFormat::Wav:
            return {BitDepth::Int16, BitDepth::Int24, BitDepth::Int32, BitDepth::Float32};
        case ExportFormat::Flac:
        case ExportFormat::Alac:
            return {BitDepth::Int16, BitDepth::Int24};
        case ExportFormat::Aiff:
        case ExportFormat::Caf:
            return {BitDepth::Int16, BitDepth::Int24, BitDepth::Float32};
        case ExportFormat::Aac:
            return {};
    }
    return {BitDepth::Int24};
}

std::vector<uint32_t> supported_sample_rates(ExportFormat fmt) {
    if (fmt == ExportFormat::Aac) {
        return {0, 44100, 48000};
    }
    return {0, 44100, 48000, 88200, 96000};
}

bool format_supports_dither(const ExportOptions& opts) {
    return opts.format != ExportFormat::Aac && opts.bit_depth == BitDepth::Int16;
}

uint64_t estimate_export_bytes(double duration_sec, uint32_t source_sr, const ExportOptions& opts) {
    if (duration_sec <= 0.0) return 0;
    const uint32_t sr = (opts.sample_rate > 0) ? opts.sample_rate : std::max<uint32_t>(44100, source_sr);
    const uint32_t ch = opts.mono_downmix ? 1 : 2;
    if (opts.format == ExportFormat::Aac) {
        const double kbps = static_cast<double>(std::clamp<uint32_t>(opts.bitrate_kbps, 96, 320));
        return static_cast<uint64_t>(duration_sec * (kbps * 1000.0 / 8.0));
    }
    uint32_t bps = 3;
    switch (opts.bit_depth) {
        case BitDepth::Int16:   bps = 2; break;
        case BitDepth::Int24:   bps = 3; break;
        case BitDepth::Int32:
        case BitDepth::Float32: bps = 4; break;
    }
    const double raw = duration_sec * static_cast<double>(sr) * static_cast<double>(ch * bps);
    if (opts.format == ExportFormat::Flac || opts.format == ExportFormat::Alac) {
        // Lossless audio typically compresses to ~60-65% of raw PCM
        return static_cast<uint64_t>(raw * 0.62);
    }
    return static_cast<uint64_t>(raw) + 44;
}

bool afconvert_available() {
    return std::filesystem::exists("/usr/bin/afconvert");
}

dsp::StereoAudio resample_audio(const dsp::StereoAudio& audio, uint32_t target_sr) {
    if (audio.sr == target_sr || audio.empty()) return audio;
    const double ratio = static_cast<double>(target_sr) / static_cast<double>(audio.sr);
    const size_t out_len = std::max<size_t>(1, static_cast<size_t>(std::llround(static_cast<double>(audio.size()) * ratio)));
    constexpr double a = 3.0;
    const double scale = std::min(1.0, ratio);
    const int support = static_cast<int>(std::ceil(a / scale));

    auto resample_ch = [&](const std::vector<double>& src) {
        const int n = static_cast<int>(src.size());
        std::vector<double> dst(out_len, 0.0);
        dsp::parallel_for(out_len, [&](size_t i) {
            const double center = static_cast<double>(i) / ratio;
            const int base = static_cast<int>(std::floor(center));
            double acc = 0.0;
            double wsum = 0.0;
            for (int k = base - support; k <= base + support; ++k) {
                const int idx = std::clamp(k, 0, n - 1);
                const double x = (center - static_cast<double>(k)) * scale;
                double w = 0.0;
                if (std::abs(x) < 1e-9) {
                    w = 1.0;
                } else if (std::abs(x) < a) {
                    const double px = dsp::kPi * x;
                    const double px_a = px / a;
                    w = (std::sin(px) / px) * (std::sin(px_a) / px_a);
                }
                acc += src[static_cast<size_t>(idx)] * w;
                wsum += w;
            }
            dst[i] = (std::abs(wsum) > 1e-12) ? (acc / wsum) : 0.0;
        });
        return dst;
    };

    auto fut_r = std::async(std::launch::async, [&]() { return resample_ch(audio.right); });
    auto left = resample_ch(audio.left);
    return dsp::StereoAudio{std::move(left), fut_r.get(), target_sr};
}

dsp::StereoAudio load_audio(const std::string& path, std::optional<uint32_t> target_sr) {
    if (!std::filesystem::exists(path)) {
        throw std::runtime_error("Audio file not found: " + path);
    }

    @autoreleasepool {
        NSString* nsPath = [NSString stringWithUTF8String:path.c_str()];
        NSURL* url = [NSURL fileURLWithPath:nsPath];
        ExtAudioFileRef extFile = nullptr;
        OSStatus status = ExtAudioFileOpenURL((__bridge CFURLRef)url, &extFile);
        if (status != noErr || !extFile) {
            throw std::runtime_error("Unsupported or unreadable audio format: " + path);
        }

        AudioStreamBasicDescription fileFmt{};
        UInt32 propSize = sizeof(fileFmt);
        status = ExtAudioFileGetProperty(extFile, kExtAudioFileProperty_FileDataFormat, &propSize, &fileFmt);
        if (status != noErr) {
            ExtAudioFileDispose(extFile);
            throw std::runtime_error("Failed reading audio stream format: " + path);
        }

        const uint32_t sr = fileFmt.mSampleRate > 1.0 ? static_cast<uint32_t>(std::llround(fileFmt.mSampleRate)) : 44100;
        const uint32_t srcCh = std::max<uint32_t>(1, fileFmt.mChannelsPerFrame);
        const uint32_t clientCh = (srcCh == 1) ? 1 : 2;

        AudioStreamBasicDescription clientFmt{};
        clientFmt.mSampleRate = static_cast<Float64>(sr);
        clientFmt.mFormatID = kAudioFormatLinearPCM;
        clientFmt.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
        clientFmt.mBitsPerChannel = 32;
        clientFmt.mChannelsPerFrame = clientCh;
        clientFmt.mBytesPerFrame = clientCh * sizeof(float);
        clientFmt.mFramesPerPacket = 1;
        clientFmt.mBytesPerPacket = clientFmt.mBytesPerFrame;

        status = ExtAudioFileSetProperty(extFile, kExtAudioFileProperty_ClientDataFormat, sizeof(clientFmt), &clientFmt);
        if (status != noErr) {
            ExtAudioFileDispose(extFile);
            throw std::runtime_error("Failed configuring PCM decoder format for: " + path);
        }

        SInt64 estFrames = 0;
        UInt32 lenSize = sizeof(estFrames);
        ExtAudioFileGetProperty(extFile, kExtAudioFileProperty_FileLengthFrames, &lenSize, &estFrames);

        dsp::StereoAudio audio;
        audio.sr = sr;
        if (estFrames > 0) {
            audio.left.reserve(static_cast<size_t>(estFrames));
            audio.right.reserve(static_cast<size_t>(estFrames));
        }

        constexpr UInt32 kChunkFrames = 8192;
        std::vector<float> buf(kChunkFrames * clientCh);
        AudioBufferList abl{};
        abl.mNumberBuffers = 1;
        abl.mBuffers[0].mNumberChannels = clientCh;

        while (true) {
            UInt32 numFrames = kChunkFrames;
            abl.mBuffers[0].mDataByteSize = numFrames * clientFmt.mBytesPerFrame;
            abl.mBuffers[0].mData = buf.data();

            status = ExtAudioFileRead(extFile, &numFrames, &abl);
            if (status != noErr) {
                ExtAudioFileDispose(extFile);
                throw std::runtime_error("Audio decode error while reading: " + path);
            }
            if (numFrames == 0) break;

            if (clientCh == 1) {
                for (UInt32 i = 0; i < numFrames; ++i) {
                    const double v = std::isfinite(buf[i]) ? static_cast<double>(buf[i]) : 0.0;
                    audio.left.push_back(v);
                    audio.right.push_back(v);
                }
            } else {
                for (UInt32 i = 0; i < numFrames; ++i) {
                    const float fl = buf[i * 2];
                    const float fr = buf[i * 2 + 1];
                    audio.left.push_back(std::isfinite(fl) ? static_cast<double>(fl) : 0.0);
                    audio.right.push_back(std::isfinite(fr) ? static_cast<double>(fr) : 0.0);
                }
            }
        }

        ExtAudioFileDispose(extFile);

        if (audio.empty()) {
            throw std::runtime_error("Decoded audio file contained zero samples.");
        }
        audio.sanitize();
        if (target_sr.has_value() && audio.sr != *target_sr) {
            audio = resample_audio(audio, *target_sr);
        }
        return audio;
    }
}

uint64_t save_audio(const dsp::StereoAudio& audio, const std::string& out_path, const ExportOptions& opts) {
    const std::filesystem::path p(out_path);
    if (p.has_parent_path() && !p.parent_path().empty()) {
        std::filesystem::create_directories(p.parent_path());
    }

    // Resample if requested, with inter-sample true-peak protection after SRC
    dsp::StereoAudio prepared = audio;
    uint32_t target_sr = (opts.sample_rate > 0) ? opts.sample_rate : audio.sr;
    if (opts.format == ExportFormat::Aac && target_sr > 48000) {
        target_sr = 48000;
    }
    if (target_sr != prepared.sr) {
        prepared = resample_audio(prepared, target_sr);
        const double tp = dsp::measure_true_peak_linear(prepared);
        const double safe = std::pow(10.0, -0.2 / 20.0);
        if (tp > safe) {
            const double trim = safe / (tp + 1e-9);
            for (size_t i = 0; i < prepared.size(); ++i) {
                prepared.left[i] *= trim;
                prepared.right[i] *= trim;
            }
        }
    }

    if (opts.format == ExportFormat::Wav) {
        return write_wav_file(prepared, out_path, opts.bit_depth, opts.dither, opts.mono_downmix);
    }

    if (!afconvert_available()) {
        throw std::runtime_error("Exporting " + export_format_name(opts.format) + " requires macOS /usr/bin/afconvert.");
    }

    const std::string tmp_wav = make_temp_wav_path();
    const BitDepth src_bd = (opts.format == ExportFormat::Aac) ? BitDepth::Int24 : opts.bit_depth;
    write_wav_file(prepared, tmp_wav, src_bd, opts.dither, opts.mono_downmix);

    std::vector<std::string> args;
    switch (opts.format) {
        case ExportFormat::Flac:
            args = {"-f", "flac", "-d", "flac", tmp_wav, out_path};
            break;
        case ExportFormat::Aiff:
            if (opts.bit_depth == BitDepth::Float32) {
                args = {"-f", "AIFC", "-d", "BEF32", tmp_wav, out_path};
            } else if (opts.bit_depth == BitDepth::Int16) {
                args = {"-f", "AIFF", "-d", "BEI16", tmp_wav, out_path};
            } else {
                args = {"-f", "AIFF", "-d", "BEI24", tmp_wav, out_path};
            }
            break;
        case ExportFormat::Alac:
            args = {"-f", "m4af", "-d", "alac", tmp_wav, out_path};
            break;
        case ExportFormat::Aac: {
            const uint32_t bps = std::clamp<uint32_t>(opts.bitrate_kbps, 96, 320) * 1000;
            args = {"-f", "m4af", "-d", "aac", "-b", std::to_string(bps), tmp_wav, out_path};
            break;
        }
        case ExportFormat::Caf:
            if (opts.bit_depth == BitDepth::Float32) {
                args = {"-f", "caff", "-d", "LEF32", tmp_wav, out_path};
            } else if (opts.bit_depth == BitDepth::Int16) {
                args = {"-f", "caff", "-d", "LEI16", tmp_wav, out_path};
            } else {
                args = {"-f", "caff", "-d", "LEI24", tmp_wav, out_path};
            }
            break;
        case ExportFormat::Wav:
            break;
    }

    const bool ok = run_afconvert(args);
    std::error_code ec;
    std::filesystem::remove(tmp_wav, ec);
    if (!ok || !std::filesystem::exists(out_path)) {
        throw std::runtime_error("Failed encoding " + export_format_name(opts.format) + " via macOS afconvert.");
    }
    return static_cast<uint64_t>(std::filesystem::file_size(out_path));
}

uint64_t save_audio(const dsp::StereoAudio& audio, const std::string& out_path, const std::string& fmt) {
    ExportOptions opts;
    if (fmt == "wav_16") {
        opts.format = ExportFormat::Wav;
        opts.bit_depth = BitDepth::Int16;
        opts.dither = DitherMode::Tpdf;
    } else if (fmt == "wav_24") {
        opts.format = ExportFormat::Wav;
        opts.bit_depth = BitDepth::Int24;
    } else if (fmt == "wav_32f") {
        opts.format = ExportFormat::Wav;
        opts.bit_depth = BitDepth::Float32;
    } else if (fmt == "flac") {
        opts.format = ExportFormat::Flac;
        opts.bit_depth = BitDepth::Int24;
    } else if (fmt == "m4a") {
        opts.format = ExportFormat::Aac;
        opts.bitrate_kbps = 256;
    } else {
        throw std::runtime_error("Unsupported export format: " + fmt);
    }
    return save_audio(audio, out_path, opts);
}

} // namespace auramaster::audio
