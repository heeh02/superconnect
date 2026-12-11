#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
node "$ROOT/tools/generate-theme-tokens.mjs" --check
node "$ROOT/tools/generate-receiver-display-mode-contract.mjs" --check

test ! -e "$ROOT/mac/Sources/superconnect-app/Views/Components/SuperconnectThemeTokens.generated.swift"
grep -Fq 'public enum SuperconnectTheme' \
  "$ROOT/mac/Sources/SuperconnectDesignSystem/SuperconnectThemeTokens.generated.swift"

grep -Fq 'SuperconnectTheme.canvas' \
  "$ROOT/mac/Sources/superconnect-app/Views/DashboardView.swift"
grep -Fq 'import SuperconnectDesignSystem' \
  "$ROOT/mac/Sources/superconnect-app/Views/DashboardView.swift"
grep -Fq 'Theme.canvas' "$ROOT/harmony/entry/src/main/ets/ui/IdleView.ets"
grep -Fq 'SuperconnectTheme.canvas' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/MainActivity.kt"
for token in radius radiusLarge gap padding sectionGap controlMinHeight touchTargetMin \
  titleSize headingSize bodySize bodyMobileSize smallSize captionSize; do
  grep -Fq "const val $token" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SuperconnectTheme.kt"
done
grep -Fq 'receiverChromeLayout' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ControlPanel.kt"
grep -Fq 'receiverChromeLayout' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverWindowController.kt"
grep -Fq '#include "win/windows_theme_tokens.generated.hpp"' \
  "$ROOT/windows/src/win/windows_device_home.cpp"
grep -Fq 'theme::canvasRgb' \
  "$ROOT/windows/src/win/windows_device_home.cpp"
grep -Fq 'internal enum SuperconnectThemeTokens' \
  "$ROOT/ui/generated/ipados/SuperconnectThemeTokens.generated.swift"
grep -Fq 'ReceiverDisplayModeContract.previewMaxWidthFraction' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverChromeLayout.kt"
grep -Fq 'ReceiverDisplayModeContract.previewMaxWidthFraction' \
  "$ROOT/harmony/entry/src/main/ets/presentation/ReceiverLayout.ets"
grep -Fq 'const val sendThisDevice = "sendThisDevice"' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverDisplayModeContract.generated.kt"
grep -Fq 'public enum ReceiverExperienceCopyKey' \
  "$ROOT/mac/Sources/SuperconnectDesignSystem/ReceiverDisplayModeContract.generated.swift"
grep -Fq 'copyKeySendThisDevice' \
  "$ROOT/ui/generated/windows/receiver_display_mode_contract.generated.hpp"

printf 'ok: themed GUIs, receiver-display outputs and PXV1 semantic keys match shared UI contracts\n'
