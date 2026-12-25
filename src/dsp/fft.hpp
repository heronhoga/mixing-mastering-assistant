#pragma once

#include <complex>
#include <cstddef>
#include <thread>
#include <vector>

namespace auramaster::dsp {

using Complex = std::complex<double>;

size_t next_power_of_two(size_t n);

/// In-place iterative radix-2 Cooley-Tukey FFT. `buf.size()` must be a power of 2.
/// If `inverse` is true, computes unnormalized inverse DFT (divide by N separately).
void fft_inplace(std::vector<Complex>& buf, bool inverse = false);

/// Simple thread-safe parallel-for across [0, count) using hardware concurrency.
template <typename Fn>
void parallel_for(size_t count, Fn&& fn) {
    if (count == 0) return;
    const unsigned hw = std::max(1u, std::thread::hardware_concurrency());
    const size_t num_threads = std::min<size_t>(hw, count);
    if (num_threads <= 1 || count < 4) {
        for (size_t i = 0; i < count; ++i) fn(i);
        return;
    }
    std::vector<std::thread> workers;
    workers.reserve(num_threads - 1);
    const size_t chunk = (count + num_threads - 1) / num_threads;
    for (size_t t = 1; t < num_threads; ++t) {
        const size_t start = t * chunk;
        if (start >= count) break;
        const size_t end = std::min(count, start + chunk);
        workers.emplace_back([start, end, &fn]() {
            for (size_t i = start; i < end; ++i) fn(i);
        });
    }
    const size_t main_end = std::min(count, chunk);
    for (size_t i = 0; i < main_end; ++i) fn(i);
    for (auto& w : workers) w.join();
}

} // namespace auramaster::dsp
