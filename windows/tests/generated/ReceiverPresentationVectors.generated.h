#pragma once
#include "presentation/receiver_presentation.hpp"
#include <cstddef>
#include <cstdint>
#include <iterator>

struct SharedReceiverPresentationStep {
  superconnect::ReceiverPresentationEvent event;
  bool accepted;
};
struct SharedReceiverPresentationExpected {
  superconnect::ReceiverPhase phase;
  superconnect::ReceiverInputState control;
  superconnect::ReceiverPresentationTone tone;
  superconnect::ReceiverPresentationReason reason;
  superconnect::ReceiverPresentationAction action;
  superconnect::ReceiverPresentationReason noticeReason;
  superconnect::ReceiverPresentationAction noticeAction;
  uint64_t generation;
  uint32_t videoWidth;
  uint32_t videoHeight;
  bool listenerReady;
  bool anchorDecoded;
  bool anchorPresented;
  bool showsVideo;
};
struct SharedReceiverPresentationTrace {
  const char* name;
  const SharedReceiverPresentationStep* steps;
  std::size_t stepCount;
  SharedReceiverPresentationExpected expected;
};

inline constexpr SharedReceiverPresentationStep kSharedPresentationSteps0[] = {
  {{superconnect::ReceiverPresentationFact::listenerBinding, UINT64_C(0), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::listenerListening, UINT64_C(0), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::admissionAccepted, UINT64_C(7), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::admissionAwaitingApproval, UINT64_C(7), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::admissionApproved, UINT64_C(7), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::sessionReady, UINT64_C(7), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::mediaConfigured, UINT64_C(7), 2880, 1920, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::mediaAnchorDecoded, UINT64_C(7), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::inputRemote, UINT64_C(7), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
};
inline constexpr SharedReceiverPresentationStep kSharedPresentationSteps1[] = {
  {{superconnect::ReceiverPresentationFact::listenerListening, UINT64_C(0), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::admissionAccepted, UINT64_C(8), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::sessionReady, UINT64_C(8), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::mediaConfigured, UINT64_C(8), 1920, 1080, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::mediaAnchorDecoded, UINT64_C(8), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::sessionClosed, UINT64_C(8), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::admissionAccepted, UINT64_C(9), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::mediaAnchorDecoded, UINT64_C(8), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, false},
};
inline constexpr SharedReceiverPresentationStep kSharedPresentationSteps2[] = {
  {{superconnect::ReceiverPresentationFact::listenerListening, UINT64_C(0), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::admissionAccepted, UINT64_C(11), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::sessionReady, UINT64_C(11), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::mediaConfigured, UINT64_C(11), 2560, 1600, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::mediaAnchorDecoded, UINT64_C(11), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::mediaRecoveryStarted, UINT64_C(11), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::decoderFatal}, true},
  {{superconnect::ReceiverPresentationFact::mediaDegraded, UINT64_C(11), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::udpFallback}, true},
  {{superconnect::ReceiverPresentationFact::listenerRebinding, UINT64_C(0), 0, 0, true, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::wirelessEndpointChanged}, true},
};
inline constexpr SharedReceiverPresentationStep kSharedPresentationSteps3[] = {
  {{superconnect::ReceiverPresentationFact::listenerListening, UINT64_C(0), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::admissionAccepted, UINT64_C(20), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::sessionReady, UINT64_C(20), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::mediaConfigured, UINT64_C(20), 1280, 720, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::mediaAnchorDecoded, UINT64_C(20), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, true},
  {{superconnect::ReceiverPresentationFact::admissionAccepted, UINT64_C(21), 0, 0, false, 0, UINT64_C(0), superconnect::ReceiverPresentationReason::none}, false},
};
inline constexpr SharedReceiverPresentationTrace kSharedReceiverPresentationTraces[] = {
  {"listener_auth_media_and_input", kSharedPresentationSteps0, std::size(kSharedPresentationSteps0), {superconnect::ReceiverPhase::streaming, superconnect::ReceiverInputState::remote, superconnect::ReceiverPresentationTone::success, superconnect::ReceiverPresentationReason::none, superconnect::ReceiverPresentationAction::none, superconnect::ReceiverPresentationReason::none, superconnect::ReceiverPresentationAction::none, UINT64_C(7), 2880, 1920, true, true, false, true}},
  {"stale_generation_cannot_repaint_replacement", kSharedPresentationSteps1, std::size(kSharedPresentationSteps1), {superconnect::ReceiverPhase::authenticating, superconnect::ReceiverInputState::unavailable, superconnect::ReceiverPresentationTone::busy, superconnect::ReceiverPresentationReason::none, superconnect::ReceiverPresentationAction::none, superconnect::ReceiverPresentationReason::none, superconnect::ReceiverPresentationAction::none, UINT64_C(9), 0, 0, true, false, false, false}},
  {"recovery_fallback_and_listener_notice", kSharedPresentationSteps2, std::size(kSharedPresentationSteps2), {superconnect::ReceiverPhase::degraded, superconnect::ReceiverInputState::unavailable, superconnect::ReceiverPresentationTone::busy, superconnect::ReceiverPresentationReason::udpFallback, superconnect::ReceiverPresentationAction::fallBackToReliableTransport, superconnect::ReceiverPresentationReason::wirelessEndpointChanged, superconnect::ReceiverPresentationAction::rebindWirelessListener, UINT64_C(11), 2560, 1600, true, true, false, true}},
  {"active_anchor_rejects_new_admission_owner", kSharedPresentationSteps3, std::size(kSharedPresentationSteps3), {superconnect::ReceiverPhase::streaming, superconnect::ReceiverInputState::unavailable, superconnect::ReceiverPresentationTone::success, superconnect::ReceiverPresentationReason::none, superconnect::ReceiverPresentationAction::none, superconnect::ReceiverPresentationReason::none, superconnect::ReceiverPresentationAction::none, UINT64_C(20), 1280, 720, true, true, false, true}},
};
