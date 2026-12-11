#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/mac/Sources/superconnect-app/App/AppMain.swift"
SHUTDOWN="$ROOT/mac/Sources/superconnect-app/App/AppShutdownCoordinator.swift"
PRIVATE="$ROOT/mac/Sources/SuperconnectPrivateReverseSink"
MIRROR="$ROOT/mac/Sources/superconnect-app/Views/MacPrivateReceiverMirrorWindow.swift"

[[ -f "$APP" ]] || {
    printf 'mac_app_main_missing\n' >&2
    exit 1
}
[[ -f "$SHUTDOWN" ]] || {
    printf 'mac_app_shutdown_coordinator_missing\n' >&2
    exit 1
}

mapfile_output="$(rg -n 'NSWindow\(' \
    "$ROOT/mac/Sources/superconnect-app" "$PRIVATE" || true)"
window_count="$(printf '%s\n' "$mapfile_output" | sed '/^$/d' | wc -l | tr -d ' ')"
if [[ "$window_count" != "2" ]]; then
    printf 'mac_product_window_constructor_count: expected=2 actual=%s\n%s\n' \
        "$window_count" "$mapfile_output" >&2
    exit 1
fi
for owner in "$APP" "$MIRROR"; do
    [[ -f "$owner" ]] && [[ "$(rg -c 'NSWindow\(' "$owner" || true)" == "1" ]] || {
        printf 'mac_product_window_owner_invalid: %s\n' "${owner#$ROOT/}" >&2
        exit 1
    }
done

if rg -n 'ReceiverWindowController|NSPanel\(|WindowGroup|openWindow\(' \
    "$ROOT/mac/Sources/superconnect-app" "$PRIVATE"; then
    printf 'mac_unowned_window_path_present\n' >&2
    exit 1
fi

for proof in \
    'win.isReleasedWhenClosed = false' \
    'func applicationShouldHandleReopen' \
    'func applicationShouldTerminate' \
    'func applicationWillTerminate' \
    'AppShutdownCoordinator(totalDeadline: 1.5)' \
    'env.store.stop()' \
    'env.coordinator.takeShutdownWork()' \
    'application.reply(toApplicationShouldTerminate: true)'
do
    grep -Fq "$proof" "$APP" || {
        printf 'mac_single_window_lifecycle_proof_missing: %s\n' "$proof" >&2
        exit 1
    }
done

if grep -Fq 'env.coordinator.disconnectAll()' "$APP"; then
    printf 'mac_shutdown_blocks_main_thread_on_disconnect_all\n' >&2
    exit 1
fi

for proof in \
    'workerQueue.async' \
    'group.notify(queue: completionQueue)' \
    'completionQueue.asyncAfter(deadline: deadline)' \
    'guard state == .running'
do
    grep -Fq "$proof" "$SHUTDOWN" || {
        printf 'mac_bounded_shutdown_proof_missing: %s\n' "$proof" >&2
        exit 1
    }
done

for proof in \
    'final class MacPrivateReceiverMirrorWindowPresenter: NSObject, ObservableObject, NSWindowDelegate' \
    'window.delegate = self' \
    'window.isReleasedWhenClosed = false' \
    'func windowShouldClose' \
    'func windowWillClose' \
    'model.stopDisplayedPeer()'
do
    grep -Fq "$proof" "$MIRROR" || {
        printf 'mac_mirror_lifecycle_proof_missing: %s\n' "$proof" >&2
        exit 1
    }
done
if rg -n '(model|service)[?!]?\.(stop|stopAll)\(' "$MIRROR"; then
    printf 'mac_mirror_close_must_not_stop_service\n' >&2
    exit 1
fi

printf 'ok: Mac owns one main and one independent mirror; termination has bounded cleanup\n'
