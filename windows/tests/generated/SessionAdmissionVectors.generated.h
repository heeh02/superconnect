#pragma once
#include <cstddef>
#include <cstdint>
#include <iterator>

struct SharedAdmissionEvent { uint32_t kind; uint64_t owner; };
struct SharedAdmissionAction { uint32_t kind; uint32_t timerKind; uint64_t owner; uint64_t timeoutMs; };
struct SharedAdmissionCase {
  const char* name;
  const SharedAdmissionEvent* events;
  std::size_t eventCount;
  const SharedAdmissionAction* actions;
  std::size_t actionCount;
  uint64_t activeOwner;
  uint32_t pendingCount;
};

inline constexpr uint32_t kSharedAdmissionMaxPending = 4;
inline constexpr SharedAdmissionEvent kSharedEvents0[] = {
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(1)},
};
inline constexpr SharedAdmissionAction kSharedActions0[] = {
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(1), UINT64_C(10000)},
};
inline constexpr SharedAdmissionEvent kSharedEvents1[] = {
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(1)},
  {SC_ADMISSION_EVENT_AUTHENTICATED, UINT64_C(1)},
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(2)},
};
inline constexpr SharedAdmissionAction kSharedActions1[] = {
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(1), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_CLAIM, SC_ADMISSION_TIMER_NONE, UINT64_C(1), UINT64_C(0)},
  {SC_ADMISSION_EFFECT_REJECT_BUSY, SC_ADMISSION_TIMER_NONE, UINT64_C(2), UINT64_C(0)},
};
inline constexpr SharedAdmissionEvent kSharedEvents2[] = {
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(1)},
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(2)},
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(3)},
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(4)},
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(5)},
};
inline constexpr SharedAdmissionAction kSharedActions2[] = {
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(1), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(2), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(3), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(4), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_REJECT_CAPACITY, SC_ADMISSION_TIMER_NONE, UINT64_C(5), UINT64_C(0)},
};
inline constexpr SharedAdmissionEvent kSharedEvents3[] = {
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(7)},
  {SC_ADMISSION_EVENT_TIMED_OUT, UINT64_C(7)},
};
inline constexpr SharedAdmissionAction kSharedActions3[] = {
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(7), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_CLOSE, SC_ADMISSION_TIMER_NONE, UINT64_C(7), UINT64_C(0)},
};
inline constexpr SharedAdmissionEvent kSharedEvents4[] = {
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(1)},
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(2)},
  {SC_ADMISSION_EVENT_PAIRING_PROMPT, UINT64_C(2)},
  {SC_ADMISSION_EVENT_PAIRING_PROMPT, UINT64_C(99)},
};
inline constexpr SharedAdmissionAction kSharedActions4[] = {
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(1), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(2), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_PAIRING, UINT64_C(2), UINT64_C(75000)},
};
inline constexpr SharedAdmissionEvent kSharedEvents5[] = {
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(1)},
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(2)},
  {SC_ADMISSION_EVENT_AUTHENTICATED, UINT64_C(2)},
  {SC_ADMISSION_EVENT_AUTHENTICATED, UINT64_C(1)},
};
inline constexpr SharedAdmissionAction kSharedActions5[] = {
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(1), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(2), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_CLAIM, SC_ADMISSION_TIMER_NONE, UINT64_C(2), UINT64_C(0)},
  {SC_ADMISSION_EFFECT_REJECT_BUSY, SC_ADMISSION_TIMER_NONE, UINT64_C(1), UINT64_C(0)},
};
inline constexpr SharedAdmissionEvent kSharedEvents6[] = {
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(1)},
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(2)},
  {SC_ADMISSION_EVENT_AUTHENTICATED, UINT64_C(1)},
  {SC_ADMISSION_EVENT_CLOSED, UINT64_C(2)},
};
inline constexpr SharedAdmissionAction kSharedActions6[] = {
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(1), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(2), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_CLAIM, SC_ADMISSION_TIMER_NONE, UINT64_C(1), UINT64_C(0)},
};
inline constexpr SharedAdmissionEvent kSharedEvents7[] = {
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(1)},
  {SC_ADMISSION_EVENT_AUTHENTICATED, UINT64_C(1)},
  {SC_ADMISSION_EVENT_CLOSED, UINT64_C(1)},
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(2)},
};
inline constexpr SharedAdmissionAction kSharedActions7[] = {
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(1), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_CLAIM, SC_ADMISSION_TIMER_NONE, UINT64_C(1), UINT64_C(0)},
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(2), UINT64_C(10000)},
};
inline constexpr SharedAdmissionEvent kSharedEvents8[] = {
  {SC_ADMISSION_EVENT_ACCEPTED, UINT64_C(4)},
  {SC_ADMISSION_EVENT_AUTHENTICATED, UINT64_C(4)},
  {SC_ADMISSION_EVENT_TIMED_OUT, UINT64_C(4)},
};
inline constexpr SharedAdmissionAction kSharedActions8[] = {
  {SC_ADMISSION_EFFECT_ARM_TIMER, SC_ADMISSION_TIMER_AUTHENTICATION, UINT64_C(4), UINT64_C(10000)},
  {SC_ADMISSION_EFFECT_CLAIM, SC_ADMISSION_TIMER_NONE, UINT64_C(4), UINT64_C(0)},
};
inline constexpr SharedAdmissionCase kSharedAdmissionCases[] = {
  {"accepted-starts-auth-deadline", kSharedEvents0, std::size(kSharedEvents0), kSharedActions0, std::size(kSharedActions0), UINT64_C(0), 1},
  {"active-session-rejects-new-peer-immediately", kSharedEvents1, std::size(kSharedEvents1), kSharedActions1, std::size(kSharedActions1), UINT64_C(1), 0},
  {"pending-capacity-rejects-fifth-peer", kSharedEvents2, std::size(kSharedEvents2), kSharedActions2, std::size(kSharedActions2), UINT64_C(0), 4},
  {"silent-peer-times-out", kSharedEvents3, std::size(kSharedEvents3), kSharedActions3, std::size(kSharedActions3), UINT64_C(0), 0},
  {"pairing-prompt-extends-only-its-owner", kSharedEvents4, std::size(kSharedEvents4), kSharedActions4, std::size(kSharedActions4), UINT64_C(0), 2},
  {"auth-race-keeps-first-winner", kSharedEvents5, std::size(kSharedEvents5), kSharedActions5, std::size(kSharedActions5), UINT64_C(2), 0},
  {"pending-close-does-not-release-active", kSharedEvents6, std::size(kSharedEvents6), kSharedActions6, std::size(kSharedActions6), UINT64_C(1), 0},
  {"active-close-releases-slot", kSharedEvents7, std::size(kSharedEvents7), kSharedActions7, std::size(kSharedActions7), UINT64_C(0), 1},
  {"claimed-peer-ignores-old-timeout", kSharedEvents8, std::size(kSharedEvents8), kSharedActions8, std::size(kSharedActions8), UINT64_C(4), 0},
};
