#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DASHBOARD="$ROOT/mac/Sources/superconnect-app/Views/DashboardView.swift"
ONBOARDING="$ROOT/mac/Sources/superconnect-app/Views/OnboardingView.swift"
FLOW="$ROOT/mac/Sources/superconnect-app/Views/DashboardWorkspaceFlow.swift"
APP_MAIN="$ROOT/mac/Sources/superconnect-app/App/AppMain.swift"
COPY="$ROOT/mac/Sources/superconnect-app/Views/MacReceiverExperienceCopy.swift"
COPY_KEYS="$ROOT/mac/Sources/SuperconnectDesignSystem/ReceiverDisplayModeContract.generated.swift"

fail() {
    printf 'mac_dashboard_navigation_invalid: %s\n' "$1" >&2
    exit 1
}

grep -Fq 'struct DashboardWorkspaceFlow' "$FLOW" \
    || fail 'value-only workspace flow is missing'
grep -Fq 'OnboardingView(' "$DASHBOARD" \
    || fail 'source onboarding is not composed'
grep -Fq 'if shouldPresentSourceOnboarding' "$DASHBOARD" \
    || fail 'source onboarding is not inline'
grep -Fq 'private var sourceOnboarding: some View' "$DASHBOARD" \
    || fail 'source onboarding does not own a bounded detail layout'
grep -Fq 'GeometryReader { bounds in' "$DASHBOARD" \
    || fail 'source split may expand the root beyond the visible window'
grep -Fq 'HStack(spacing: 0)' "$DASHBOARD" \
    || fail 'source workspace is not owned by the bounded single-window layout'
grep -Fq '.frame(width: bounds.size.width, height: bounds.size.height)' "$DASHBOARD" \
    || fail 'source split is not pinned to the remaining window rectangle'
if grep -Fq 'NavigationSplitView' "$DASHBOARD"; then
    fail 'system split view can displace source content when hot-switching at minimum size'
fi
grep -Fq '.defaultScrollAnchor(.top)' "$DASHBOARD" \
    || fail 'source onboarding can vertically center and clip at minimum window height'
grep -Fq 'maxHeight: .infinity,' "$DASHBOARD" \
    || fail 'dashboard does not constrain source navigation to the window height'
grep -Fq 'vm.prepareSourceWorkspace()' "$DASHBOARD" \
    || fail 'source selection does not refresh its read-only permission snapshot'
if grep -Fq '.sheet(isPresented:' "$DASHBOARD"; then
    fail 'workspace selection may not create a modal sheet'
fi
grep -Fq 'Button("稍后再说", action: onDefer)' "$ONBOARDING" \
    || fail 'defer escape action is missing'
grep -Eq 'Button\(.*MacReceiverExperienceCopy[.]text\([.]receiveScreen\).*action: onReturnToReceiver\)' "$ONBOARDING" \
    || fail 'receiver escape action is missing'
grep -Fq '.accessibilityIdentifier("source-onboarding-return-receiver")' "$ONBOARDING" \
    || fail 'receiver escape accessibility identity is missing'
grep -Fq '.keyboardShortcut(.cancelAction)' "$ONBOARDING" \
    || fail 'defer keyboard escape is missing'
grep -Fq 'case receiveScreen = "receiveScreen"' "$COPY_KEYS" \
    || fail 'receiver escape uses an unknown generated copy key'
grep -Fq 'case .receiveScreen:' "$COPY" \
    || fail 'receiver escape has no native copy consumer'
grep -Fq 'withTitle: "退出 Superconnect"' "$APP_MAIN" \
    || fail 'status menu quit action is missing'

for file in "$DASHBOARD" "$ONBOARDING" "$FLOW" "$APP_MAIN"; do
    lines="$(wc -l < "$file" | tr -d '[:space:]')"
    (( lines <= 500 )) || fail "${file#$ROOT/} exceeds 500 lines ($lines)"
done

printf 'ok: source workspace guidance is inline and always exposes bounded exit paths\n'
