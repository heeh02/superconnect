# Direct distribution and updates

Keep the Store v3 signed companion and receiver manifest distinct from the standalone Direct v4
artifact inspection. Direct delivery binds the native signer, package identity, source tree, update
channel, predecessor and payload hashes. Run `zsh tools/check-release-manifest-direct-v4.sh`.
Release checks use actual signed artifacts and native inspectors. No host-only fixture, portable
preview or test key is eligible for a stable feed.
