#include "player.hpp"

#import <AudioToolbox/AudioToolbox.h>

#include <algorithm>
#include <cmath>
#include <cstring>

namespace auramaster::audio {

namespace {

OSStatus render_callback(void* inRefCon,
                         AudioUnitRenderActionFlags* /*ioActionFlags*/,
                         const AudioTimeStamp* /*inTimeStamp*/,
                         UInt32 /*inBusNumber*/,
                         UInt32 inNumberFrames,
                         AudioBufferList* ioData) {
    auto* player = static_cast<ABPlayer*>(inRefCon);
    if (!ioData || ioData->mNumberBuffers < 2) return noErr;
    float* out_l = static_cast<float*>(ioData->mBuffers[0].mData);
    float* out_r = static_cast<float*>(ioData->mBuffers[1].mData);
    player->render_frames(out_l, out_r, inNumberFrames);
    return noErr;
}

double db_to_lin(double db) {
    return std::pow(10.0, db / 20.0);
}

} // namespace

ABPlayer::ABPlayer() = default;

ABPlayer::~ABPlayer() {
    teardown_audio_unit();
}

void ABPlayer::ensure_audio_unit(uint32_t sample_rate) {
    if (audio_unit_ && unit_sr_ == sample_rate) return;
    const bool was_playing = playing_.load();
    teardown_audio_unit();

    AudioComponentDescription desc{};
    desc.componentType = kAudioUnitType_Output;
    desc.componentSubType = kAudioUnitSubType_DefaultOutput;
    desc.componentManufacturer = kAudioUnitManufacturer_Apple;

    AudioComponent comp = AudioComponentFindNext(nullptr, &desc);
    if (!comp) return;

    AudioUnit unit = nullptr;
    if (AudioComponentInstanceNew(comp, &unit) != noErr || !unit) return;

    AudioStreamBasicDescription fmt{};
    fmt.mSampleRate = static_cast<Float64>(sample_rate);
    fmt.mFormatID = kAudioFormatLinearPCM;
    fmt.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved;
    fmt.mBitsPerChannel = 32;
    fmt.mChannelsPerFrame = 2;
    fmt.mFramesPerPacket = 1;
    fmt.mBytesPerFrame = sizeof(float);
    fmt.mBytesPerPacket = sizeof(float);

    AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt, sizeof(fmt));

    AURenderCallbackStruct cb{};
    cb.inputProc = render_callback;
    cb.inputProcRefCon = this;
    AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof(cb));

    if (AudioUnitInitialize(unit) != noErr) {
        AudioComponentInstanceDispose(unit);
        return;
    }

    audio_unit_ = unit;
    unit_sr_ = sample_rate;
    if (was_playing) {
        playing_.store(true);
        AudioOutputUnitStart(unit);
    }
}

void ABPlayer::teardown_audio_unit() {
    if (!audio_unit_) return;
    AudioUnit unit = static_cast<AudioUnit>(audio_unit_);
    AudioOutputUnitStop(unit);
    AudioUnitUninitialize(unit);
    AudioComponentInstanceDispose(unit);
    audio_unit_ = nullptr;
}

void ABPlayer::set_buffer(ABSource kind, std::shared_ptr<const dsp::StereoAudio> audio) {
    uint32_t sr = unit_sr_;
    {
        std::lock_guard<std::mutex> lock(buf_mutex_);
        buffers_[static_cast<int>(kind)] = audio;
        if (audio && audio->sr > 0 && (kind == ABSource::Target || kind == ABSource::Master || !buffers_[1])) {
            sr = audio->sr;
        }
    }
    if (audio && !audio->empty()) {
        ensure_audio_unit(sr);
    }
}

void ABPlayer::clear_buffer(ABSource kind) {
    std::lock_guard<std::mutex> lock(buf_mutex_);
    buffers_[static_cast<int>(kind)].reset();
}

bool ABPlayer::has_buffer(ABSource kind) const {
    std::lock_guard<std::mutex> lock(buf_mutex_);
    return buffers_[static_cast<int>(kind)] != nullptr;
}

void ABPlayer::set_active_source(ABSource src) {
    active_source_.store(static_cast<int>(src));
}

ABSource ABPlayer::active_source() const {
    return static_cast<ABSource>(active_source_.load());
}

void ABPlayer::set_gain_match(bool enabled) {
    gain_match_.store(enabled);
}

bool ABPlayer::gain_match() const {
    return gain_match_.load();
}

void ABPlayer::set_ab_gains(const dsp::ABGains& gains) {
    gain_lin_[0].store(db_to_lin(gains.master_db));
    gain_lin_[1].store(db_to_lin(gains.target_db));
    gain_lin_[2].store(db_to_lin(gains.reference_db));
}

void ABPlayer::set_volume(double vol) {
    volume_.store(std::clamp(vol, 0.0, 1.2));
}

void ABPlayer::set_loop(bool enabled, double start_sec, double end_sec) {
    loop_enabled_.store(enabled);
    const double sr = static_cast<double>(unit_sr_);
    loop_start_frame_.store(static_cast<uint64_t>(std::max(0.0, start_sec) * sr));
    loop_end_frame_.store(static_cast<uint64_t>(std::max(0.0, end_sec) * sr));
}

uint64_t ABPlayer::primary_frames() const {
    std::lock_guard<std::mutex> lock(buf_mutex_);
    if (buffers_[0]) return buffers_[0]->size();
    if (buffers_[1]) return buffers_[1]->size();
    if (buffers_[2]) return buffers_[2]->size();
    return 0;
}

double ABPlayer::duration_sec() const {
    const uint64_t f = primary_frames();
    return (f > 0 && unit_sr_ > 0) ? (static_cast<double>(f) / static_cast<double>(unit_sr_)) : 0.0;
}

double ABPlayer::current_time_sec() const {
    const uint64_t pf = primary_frames();
    if (pf == 0 || unit_sr_ == 0) return 0.0;
    const uint64_t pos = std::min(playhead_frame_.load(), pf);
    return static_cast<double>(pos) / static_cast<double>(unit_sr_);
}

bool ABPlayer::is_playing() const {
    return playing_.load();
}

void ABPlayer::play() {
    const uint64_t total = primary_frames();
    if (total == 0) return;
    ensure_audio_unit(unit_sr_);
    if (!audio_unit_) return;

    uint64_t pos = playhead_frame_.load();
    if (pos + static_cast<uint64_t>(0.05 * unit_sr_) >= total) {
        pos = 0;
    }
    if (loop_enabled_.load()) {
        const uint64_t ls = loop_start_frame_.load();
        const uint64_t le = loop_end_frame_.load();
        if (le > ls + static_cast<uint64_t>(0.25 * unit_sr_) && (pos < ls || pos >= le)) {
            pos = ls;
        }
    }
    playhead_frame_.store(pos);
    playing_.store(true);
    AudioOutputUnitStart(static_cast<AudioUnit>(audio_unit_));
}

void ABPlayer::pause() {
    playing_.store(false);
    if (audio_unit_) {
        AudioOutputUnitStop(static_cast<AudioUnit>(audio_unit_));
    }
    meter_peak_l_.store(0.0);
    meter_peak_r_.store(0.0);
    meter_rms_l_.store(0.0);
    meter_rms_r_.store(0.0);
}

void ABPlayer::seek(double sec) {
    const uint64_t total = primary_frames();
    if (total == 0) return;
    const uint64_t target = static_cast<uint64_t>(std::clamp(sec, 0.0, duration_sec()) * static_cast<double>(unit_sr_));
    playhead_frame_.store(std::min(target, total > 1 ? total - 1 : 0));
}

LiveMeterSnapshot ABPlayer::live_meters() const {
    if (!playing_.load()) return LiveMeterSnapshot{};
    return LiveMeterSnapshot{
        meter_peak_l_.load(),
        meter_peak_r_.load(),
        meter_rms_l_.load(),
        meter_rms_r_.load(),
        meter_corr_.load(),
    };
}

void ABPlayer::render_frames(float* out_l, float* out_r, uint32_t num_frames) {
    if (!playing_.load()) {
        std::memset(out_l, 0, num_frames * sizeof(float));
        std::memset(out_r, 0, num_frames * sizeof(float));
        return;
    }

    std::shared_ptr<const dsp::StereoAudio> bufs[3];
    {
        std::unique_lock<std::mutex> lock(buf_mutex_, std::try_to_lock);
        if (!lock.owns_lock()) {
            std::memset(out_l, 0, num_frames * sizeof(float));
            std::memset(out_r, 0, num_frames * sizeof(float));
            return;
        }
        bufs[0] = buffers_[0];
        bufs[1] = buffers_[1];
        bufs[2] = buffers_[2];
    }

    const uint64_t total = bufs[0] ? bufs[0]->size() : (bufs[1] ? bufs[1]->size() : (bufs[2] ? bufs[2]->size() : 0));
    if (total == 0) {
        std::memset(out_l, 0, num_frames * sizeof(float));
        std::memset(out_r, 0, num_frames * sizeof(float));
        playing_.store(false);
        return;
    }

    const int active = active_source_.load();
    const bool gm = gain_match_.load();
    double target_gain[3] = {0.0, 0.0, 0.0};
    if (active >= 0 && active < 3) {
        target_gain[active] = gm ? gain_lin_[active].load() : 1.0;
    }
    const double target_vol = volume_.load();

    const bool loop_on = loop_enabled_.load();
    const uint64_t loop_s = loop_start_frame_.load();
    const uint64_t loop_e = std::min(total, loop_end_frame_.load());
    const bool use_loop = loop_on && (loop_e > loop_s + static_cast<uint64_t>(0.25 * unit_sr_));

    // Smooth ~20ms exponential ramp for click-free A/B transitions
    const double smooth = 1.0 - std::exp(-1.0 / std::max(1.0, 0.008 * static_cast<double>(unit_sr_)));

    uint64_t pos = playhead_frame_.load();
    double pk_l = 0.0, pk_r = 0.0, sq_l = 0.0, sq_r = 0.0, sum_lr = 0.0;

    for (uint32_t i = 0; i < num_frames; ++i) {
        if (use_loop && pos >= loop_e) {
            pos = loop_s;
        } else if (pos >= total) {
            for (uint32_t j = i; j < num_frames; ++j) {
                out_l[j] = 0.0f;
                out_r[j] = 0.0f;
            }
            playhead_frame_.store(0);
            playing_.store(false);
            break;
        }

        cur_vol_ += (target_vol - cur_vol_) * smooth;
        double sl = 0.0;
        double sr = 0.0;

        for (int k = 0; k < 3; ++k) {
            cur_gain_[k] += (target_gain[k] - cur_gain_[k]) * smooth;
            if (cur_gain_[k] > 1e-6 && bufs[k] && !bufs[k]->empty()) {
                const size_t blen = bufs[k]->size();
                const size_t idx = (k == 2) ? static_cast<size_t>(pos % blen) : static_cast<size_t>(pos);
                if (idx < blen) {
                    sl += bufs[k]->left[idx] * cur_gain_[k];
                    sr += bufs[k]->right[idx] * cur_gain_[k];
                }
            }
        }

        sl *= cur_vol_;
        sr *= cur_vol_;

        out_l[i] = static_cast<float>(sl);
        out_r[i] = static_cast<float>(sr);

        pk_l = std::max(pk_l, std::abs(sl));
        pk_r = std::max(pk_r, std::abs(sr));
        sq_l += sl * sl;
        sq_r += sr * sr;
        sum_lr += sl * sr;
        ++pos;
    }

    if (playing_.load()) {
        playhead_frame_.store(pos);
    }

    const double inv_n = 1.0 / static_cast<double>(std::max<uint32_t>(1, num_frames));
    const double denom = std::sqrt(sq_l * sq_r) + 1e-12;
    meter_peak_l_.store(std::min(1.5, pk_l));
    meter_peak_r_.store(std::min(1.5, pk_r));
    meter_rms_l_.store(std::min(1.0, std::sqrt(sq_l * inv_n)));
    meter_rms_r_.store(std::min(1.0, std::sqrt(sq_r * inv_n)));
    meter_corr_.store(std::clamp(sum_lr / denom, -1.0, 1.0));
}

} // namespace auramaster::audio
