#include <array>
#include <thread>
#include <iomanip>
#include <sys/resource.h>

struct PhaseSample {
    double wall_s;
    double cpu_s;
    const char* phase;
    std::int64_t bytes;
};

struct PhaseMeasure {
    std::array<PhaseSample, 16384> samples;
    std::size_t count = 0;
    std::chrono::steady_clock::time_point origin = std::chrono::steady_clock::now();

    void record(const char* phase, std::int64_t bytes) {
        if (count == samples.size()) throw std::runtime_error("SamplesFull");
        rusage usage{};
        if (getrusage(RUSAGE_SELF, &usage) != 0) throw std::runtime_error("ResourceUsageFailed");
        const double cpu = usage.ru_utime.tv_sec + usage.ru_stime.tv_sec
            + (usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6;
        const double wall = std::chrono::duration<double>(
            std::chrono::steady_clock::now() - origin).count();
        samples[count++] = {wall, cpu, phase, bytes};
    }

    void write() const {
        std::cout << std::setprecision(12)
            << "{\"version\":\"" << LIBTORRENT_VERSION << "\",\"samples\":[";
        for (std::size_t index = 0; index < count; ++index) {
            const auto& sample = samples[index];
            if (index != 0) std::cout << ',';
            std::cout << "{\"wall_s\":" << sample.wall_s << ",\"cpu_s\":" << sample.cpu_s
                << ",\"phase\":\"" << sample.phase << "\",\"bytes\":" << sample.bytes << '}';
        }
        std::cout << "]}\n";
    }
};

static void observe_download(
    lt::session& session, lt::torrent_handle handle, PhaseMeasure& measure) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(120);
    bool flushing = false;
    while (std::chrono::steady_clock::now() < deadline) {
        session.wait_for_alert(std::chrono::milliseconds(0));
        std::vector<lt::alert*> alerts;
        session.pop_alerts(&alerts);
        for (const auto* alert : alerts) {
            if (const auto* failure = lt::alert_cast<lt::torrent_error_alert>(alert)) {
                throw std::runtime_error(failure->message());
            }
            if (lt::alert_cast<lt::hash_failed_alert>(alert)) {
                throw std::runtime_error("Piece hash mismatch");
            }
            if (!flushing && lt::alert_cast<lt::torrent_finished_alert>(alert)) {
                measure.record("flushing", handle.status().total_done);
                handle.flush_cache();
                flushing = true;
            }
            if (flushing && lt::alert_cast<lt::cache_flushed_alert>(alert)) return;
        }
        const auto status = handle.status();
        const bool checking = status.state == lt::torrent_status::checking_files
            || status.state == lt::torrent_status::checking_resume_data;
        measure.record(flushing ? "flushing" : checking ? "verifying" : "transferring",
            status.total_done);
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    throw std::runtime_error("Download deadline exceeded");
}

static void phased_download(
    const char* torrent_path, const char* output_path, int port, int repeats, bool utp = false) {
    PhaseMeasure measure;
    measure.record("startup", 0);
    std::int64_t length = 0;
    for (int repeat = 0; repeat < repeats; ++repeat) {
        lt::session session(session_settings(utp));
        lt::add_torrent_params params;
        params.ti = lt::load_torrent_file(torrent_path).ti;
        length = params.ti->total_size();
        params.save_path = output_path;
        params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
        params.flags |= lt::torrent_flags::sequential_download | lt::torrent_flags::disable_pex;
        params.max_connections = 2;
        measure.record("verifying", 0);
        const auto handle = session.add_torrent(params);
        handle.connect_peer({lt::make_address("127.0.0.1"), static_cast<unsigned short>(port)});
        observe_download(session, handle, measure);
        flush_files(torrent_path, output_path);
        measure.record("shutdown", length);
    }
    measure.record("completed", length);
    measure.write();
}
