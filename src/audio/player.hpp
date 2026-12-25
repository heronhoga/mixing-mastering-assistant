#pragma once

#include "../dsp/types.hpp"
#include <atomic>
#include <memory>
#include <mutex>

namespace auramaster::audio {

enum class ABSource : int {
    Master = 0,
    Target = 1,
    Reference = 2,
};

struct LiveMeterSnapshot {
    double peak_l = 0.0;
    double peak_r = 0.0;
    double rms_l = 0.0;
    double rms_r = 0.0;
    double correlation = 1.0;
};

/// Real-time CoreAudio AudioUnit synchronized A/B/Reference player with click-free crossfade.
class ABPlayer {
public:
    ABPlayer();
    ~ABPlayer();

    ABPlayer(const ABPlayer&) = delete;
    ABPlayer& operator=(const ABPlayer&) = delete;

    void set_buffer(ABSource kind, std::shared_ptr<const dsp::StereoAudio> audio);
    void clear_buffer(ABSource kind);
    bool has_buffer(ABSource kind) const;

    void set_active_source(ABSource src);
    ABSource active_source() const;

    void set_gain_match(bool enabled);
    bool gain_match() const;

    void set_ab_gains(const dsp::ABGains& gains);
    void set_volume(double vol);

    void set_loop(bool enabled, double start_sec, double end_sec);

    void play();
    void pause();
    void seek(double sec);

    bool is_playing() const;
    double current_time_sec() const;
    double duration_sec() const;

    LiveMeterSnapshot live_meters() const;

    // Internal render callback entry point
    void render_frames(float* out_l, float* out_r, uint32_t num_frames);

private:
    void ensure_audio_unit(uint32_t sample_rate);
    void teardown_audio_unit();
    uint64_t primary_frames() const;

    void* audio_unit_ = nullptr; // AudioUnit
    uint32_t unit_sr_ = 44100;

    mutable std::mutex buf_mutex_;
    std::shared_ptr<const dsp::StereoAudio> buffers_[3];

    std::atomic<bool> playing_{false};
    std::atomic<uint64_t> playhead_frame_{0};
    std::atomic<int> active_source_{static_cast<int>(ABSource::Target)};
    std::atomic<bool> gain_match_{true};
    std::atomic<double> gain_lin_[3] = {1.0, 1.0, 1.0};
    std::atomic<double> volume_{0.9};

    std::atomic<bool> loop_enabled_{false};
    std::atomic<uint64_t> loop_start_frame_{0};
    std::atomic<uint64_t> loop_end_frame_{0};

    // Audio-thread smoothing state (only touched by render thread)
    double cur_gain_[3] = {0.0, 1.0, 0.0};
    double cur_vol_ = 0.9;

    // Live meters published atomically
    std::atomic<double> meter_peak_l_{0.0};
    std::atomic<double> meter_peak_r_{0.0};
    std::atomic<double> meter_rms_l_{0.0};
    std::atomic<double> meter_rms_r_{0.0};
    std::atomic<double> meter_corr_{1.0};
};

} // namespace auramaster::audio
