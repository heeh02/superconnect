#pragma once

#ifdef _WIN32
#include <mfidl.h>
#include <mftransform.h>
#include <wrl/implements.h>

#include <chrono>
#include <condition_variable>
#include <mutex>
#include <stop_token>

namespace superconnect {

// One BeginGetEvent, one result. A late MF callback retains only this ticket,
// never the encoder, its generation or an owner-thread callback. EndGetEvent
// and all transform methods remain serialized on the encoder worker.
class MfEncoderEventTicket final : public Microsoft::WRL::RuntimeClass<
    Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>, IMFAsyncCallback> {
public:
    using Deadline = std::chrono::steady_clock::time_point;

    HRESULT STDMETHODCALLTYPE GetParameters(DWORD*, DWORD*) override { return E_NOTIMPL; }

    HRESULT STDMETHODCALLTYPE Invoke(IMFAsyncResult* result) override {
        std::scoped_lock lock(mutex_);
        if (!retired_) {
            result_ = result;
            ready_.notify_one();
        }
        return S_OK;
    }

    static HRESULT next(IMFMediaEventGenerator* events, Deadline deadline,
                        std::stop_token stop, MediaEventType& type) {
        if (stop.stop_requested()) return E_ABORT;
        if (std::chrono::steady_clock::now() >= deadline) return HRESULT_FROM_WIN32(WAIT_TIMEOUT);
        auto ticket = Microsoft::WRL::Make<MfEncoderEventTicket>();
        if (!ticket) return E_OUTOFMEMORY;
        HRESULT hr = events->BeginGetEvent(ticket.Get(), nullptr);
        if (FAILED(hr)) return hr;
        Microsoft::WRL::ComPtr<IMFAsyncResult> result;
        {
            std::unique_lock lock(ticket->mutex_);
            ticket->ready_.wait_until(lock, stop, deadline, [&] { return ticket->result_ != nullptr; });
            ticket->retired_ = true;
            result = std::move(ticket->result_);
        }
        if (!result) return stop.stop_requested() ? E_ABORT : HRESULT_FROM_WIN32(WAIT_TIMEOUT);
        Microsoft::WRL::ComPtr<IMFMediaEvent> event;
        if (FAILED(hr = events->EndGetEvent(result.Get(), &event))) return hr;
        HRESULT status = E_FAIL;
        if (!event || FAILED(event->GetStatus(&status))) return E_UNEXPECTED;
        if (FAILED(status)) return status;
        return event->GetType(&type);
    }

private:
    std::mutex mutex_;
    std::condition_variable_any ready_;
    Microsoft::WRL::ComPtr<IMFAsyncResult> result_;
    bool retired_ = false;
};

}  // namespace superconnect
#endif
