#pragma once

#include <mutex>

#include "superconnect_secure_connection.h"

namespace superconnect::napi {

/** Thread-safe owner shared by synchronous Core control and native media work. */
class SecureConnectionOwner final {
public:
    explicit SecureConnectionOwner(const ScSecureConnectionConfigV1& config) {
        if (sc_secure_connection_new_v1(&config, &value_) != SC_OK) value_ = nullptr;
    }
    ~SecureConnectionOwner() { Close(); }
    bool IsOpen() const {
        std::lock_guard<std::recursive_mutex> lock(mutex_);
        return value_ != nullptr;
    }
    ScSecureConnectionV1* Get() const { return value_; }
    bool IsOpenLocked() const { return value_ != nullptr; }
    std::unique_lock<std::recursive_mutex> Lock() const {
        return std::unique_lock<std::recursive_mutex>(mutex_);
    }
    bool AwaitingAdvance() const {
        std::lock_guard<std::recursive_mutex> lock(mutex_);
        return awaiting_advance_;
    }
    void MarkAwaitingAdvance() {
        std::lock_guard<std::recursive_mutex> lock(mutex_);
        awaiting_advance_ = true;
    }
    void ClearAwaitingAdvance() {
        std::lock_guard<std::recursive_mutex> lock(mutex_);
        awaiting_advance_ = false;
    }
    void Close() {
        std::lock_guard<std::recursive_mutex> lock(mutex_);
        ScSecureConnectionV1* value = value_;
        value_ = nullptr;
        awaiting_advance_ = false;
        if (value != nullptr) (void)sc_secure_connection_free_v1(value);
    }

private:
    ScSecureConnectionV1* value_ = nullptr;
    mutable std::recursive_mutex mutex_;
    bool awaiting_advance_ = false;
};

} // namespace superconnect::napi
