#include "win/windows_receiver_server.hpp"

#ifdef _WIN32
namespace superconnect {
void WindowsReceiverServer::stop_current_peer() {
    stopPeerOwner_.store(clientOwner_.load());
}

WindowsPeerControlSnapshot WindowsReceiverServer::control_snapshot() const {
    std::scoped_lock lock(sessionMutex_);
    const auto owner = readyGeneration_.load();
    if (owner == 0 || owner != controlBindingOwner_ || !session_) return {};
    return {owner, session_->state() == ReceiverSessionState::ready,
        session_->records_active(), controlBinding_};
}

bool WindowsReceiverServer::legacy_input_allowed() const {
    const auto fact = control_snapshot();
    if (!fact.ready || !fact.recordActive || !fact.binding || !fact.binding->negotiated) return false;
    return windows_legacy_input_binding(*fact.binding);
}

bool WindowsReceiverServer::send_phone_input(std::uint64_t generation, const InputEvent& event) {
    std::shared_ptr<ReceiverSession> session;
    {
        std::scoped_lock lock(sessionMutex_);
        if (!session_ || generation == 0 || generation != readyGeneration_.load()
            || generation != controlBindingOwner_ || !controlBinding_
            || !windows_phone_control_binding(*controlBinding_) || event.tool != InputTool::mouse
            || event.pointerId != 1) return false;
        session = session_;
    }
    return session->records_active() && session->send_input(event);
}

void WindowsReceiverServer::send_phone_reset(std::uint64_t generation, std::uint64_t resetId,
    std::string reason, std::function<void(bool)> settled) {
    std::shared_ptr<ReceiverSession> session;
    ScTransportStreamHandleV1* stream = nullptr;
    {
        std::scoped_lock lock(sessionMutex_);
        if (generation != 0 && generation == readyGeneration_.load()
            && generation == controlBindingOwner_) {
            session = session_;
            stream = controlBindingStream_;
        }
    }
    if (!session || !session->records_active()) {
        if (settled) settled(false);
        return;
    }
    auto completion = std::make_shared<FinalAckCompletion>();
    completion->operation = resetId;
    completion->generation = generation;
    completion->onComplete = std::move(settled);
    const bool accepted = session->send_input_reset(reason,
        [this, stream, &completion](std::vector<std::uint8_t> bytes) {
            return enqueue(stream, std::move(bytes), OutboundClass::reliable, completion);
        });
    if (!accepted) {
        Outbound failed{nullptr, {}, OutboundClass::reliable, completion};
        complete_outbound(failed, false);
    }
}

bool WindowsReceiverServer::send_input(const InputEvent& event) {
    std::shared_ptr<ReceiverSession> session;
    {
        std::scoped_lock lock(sessionMutex_);
        if (!controlBinding_ || readyGeneration_.load() == 0 || readyGeneration_.load() != controlBindingOwner_
            || !windows_legacy_input_binding(*controlBinding_))
            return false;
        session = session_;
    }
    return session && session->records_active() && session->send_input(event);
}

bool WindowsReceiverServer::send_input_reset(std::string reason) {
    std::shared_ptr<ReceiverSession> session;
    { std::scoped_lock lock(sessionMutex_); session = session_; }
    return session && session->send_input_reset(std::move(reason));
}

}  // namespace superconnect
#endif
