#pragma once

#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <new>
#include <system_error>
#include <thread>

namespace superconnect {

// Protected by the capture owner's state mutex. An encoder can fail synchronously
// from start(), before any video is admissible or a native capture needs stopping.
class SourceCapturePhase final {
public:
    bool select() {
        if (stage_ != Stage::Picker) return false;
        stage_ = Stage::Preparing;
        return true;
    }
    void startingCapture() { stage_ = Stage::Capturing; }
    void failedStart() { stage_ = Stage::Failed; }
    bool started() const { return stage_ == Stage::Capturing; }
    bool accepts(bool error) const { return started() || (error && stage_ == Stage::Preparing); }
private:
    enum class Stage { Picker, Preparing, Capturing, Failed };
    Stage stage_ = Stage::Picker;
};

// Picker -> selection -> video may be nested on one or several SDK threads.
// Keep the native object alive through every call without holding a lock in SDK code.
class SourceCaptureCalls final {
public:
    class Lease final {
    public:
        Lease(const Lease&) = delete;
        Lease& operator=(const Lease&) = delete;
        ~Lease() { if (owner_) owner_->leave(video_); }
        explicit operator bool() const { return owner_ != nullptr; }
    private:
        friend class SourceCaptureCalls;
        Lease(SourceCaptureCalls* owner, bool video) : owner_(owner), video_(video) {}
        SourceCaptureCalls* owner_;
        bool video_;
    };

    // The owner opens a generation before publication and drains before release.
    bool open(uint64_t generation) {
        std::lock_guard<std::mutex> lock(mutex_);
        if (generation == 0 || generation_ != 0 || active_ != 0) return false;
        generation_ = generation;
        return true;
    }
    Lease enter(uint64_t generation, bool video = false) {
        std::lock_guard<std::mutex> lock(mutex_);
        if (generation == 0 || generation_ != generation || (video && videoBusy_)) {
            return Lease(nullptr, false);
        }
        ++active_;
        if (video) videoBusy_ = true;
        return Lease(this, video);
    }
    void drain() {
        std::unique_lock<std::mutex> lock(mutex_);
        generation_ = 0;
        idle_.wait(lock, [this] { return active_ == 0; });
    }

private:
    void leave(bool video) {
        std::lock_guard<std::mutex> lock(mutex_);
        if (video) videoBusy_ = false;
        if (--active_ == 0) idle_.notify_all();
    }
    std::mutex mutex_;
    std::condition_variable idle_;
    uint64_t generation_ = 0;
    unsigned active_ = 0;
    bool videoBusy_ = false;
};

// One worker per module, created before capture. SDK error callbacks only queue a
// generation. A deferred stop has no authority over a later capture generation.
class SourceCaptureStopWorker final {
public:
    using Stop = void (*)(void*, uint64_t);
    ~SourceCaptureStopWorker() { shutdown(); }

    bool start(Stop stop, void* context) {
        std::lock_guard<std::mutex> lock(mutex_);
        if (closing_ || !stop) return false;
        if (worker_.joinable()) return true;
        try {
            worker_ = std::thread([this, stop, context]() {
                std::unique_lock<std::mutex> lock(mutex_);
                while (true) {
                    wake_.wait(lock, [this] { return closing_ || pending_ != 0; });
                    if (closing_) return;
                    const uint64_t generation = pending_;
                    pending_ = 0;
                    lock.unlock();
                    stop(context, generation);
                    lock.lock();
                }
            });
        } catch (const std::system_error&) {
            return false;
        } catch (const std::bad_alloc&) {
            return false;
        }
        return true;
    }
    void request(uint64_t generation) {
        std::lock_guard<std::mutex> lock(mutex_);
        if (closing_ || generation == 0) return;
        pending_ = generation;
        wake_.notify_one();
    }
    void shutdown() {
        std::thread worker;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            closing_ = true;
            wake_.notify_one();
            worker.swap(worker_);
        }
        if (worker.joinable()) worker.join();
    }

private:
    std::mutex mutex_;
    std::condition_variable wake_;
    std::thread worker_;
    uint64_t pending_ = 0;
    bool closing_ = false;
};

} // namespace superconnect
