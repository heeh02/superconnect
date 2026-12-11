# Device acceptance runbook

Begin with a fixed source SHA and the intended artifact. Distinguish developer installation from
a final signed/Store build. A successful debug install does not establish paid release acceptance.

1. Identify the actual platform, OS/API level, architecture and device type. Android uses ADB;
   HarmonyOS uses the appropriate HDC. Do not assume that a Huawei device accepts an APK.
2. Use the existing native project, not a new shell project with copied sources. Build/sign steps
   are in the platform README and [RELEASING.md](RELEASING.md).
3. Verify package/bundle, version/build, artifact hash and signer before installation.
4. Install the intended bytes; preserve user data unless the test explicitly requires clean install.
   Do not silently downgrade or uninstall another user's build.
5. Obtain normal OS capture/local-network/input consent for the actual installed app identity.
   Do not bypass system security settings to make a release appear usable.
6. Verify account/grant state, discovery, explicit trust, first frame, continued presentation,
   input where supported, preview/fullscreen, interruption/recovery and clean stop.
7. Record observations in private evidence storage; hash device identifiers and retain exact logs.
   Final acceptance additionally checks purchase/restore/refund/revocation and install/upgrade.

Harmony developer automation is available through `tools/build-harmony-device-debug.py` and
`tools/install-harmony-device-debug.py`; inspect their current `--help` and required external
profiles. Formal signing uses `harmony/build-app-store.sh`. Android developer
`android/build-apk.sh` is separate from release-signing Gradle flow.

Mac app and CLI are different permission identities. Test the product app when assessing its TCC
behavior. Developer ID/notarization/Gatekeeper, Harmony release profile, Android APK signing,
iPadOS Apple Distribution and Windows Authenticode are separate platform gates.

For detailed recovery scenarios use [CONNECTION-RELIABILITY.md](CONNECTION-RELIABILITY.md).
For physical display/latency evidence use `harmony/docs/PRESENTATION-EVIDENCE.md` and
`mac/docs/OPTICAL-WATERMARK.md` plus the release evidence validators. Never infer visible output
from decoder submission alone. Codec/refresh/input tests must match actual negotiated capabilities.
