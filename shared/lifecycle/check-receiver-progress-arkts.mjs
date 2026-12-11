#!/usr/bin/env node

// The active receiver-progress contract is an exact C-ABI record adapter, not a second ArkTS
// reducer. Keep the lifecycle gate pointed at the same fixture used by the Harmony bridge gate so
// stale copies of the old counter-only tracker cannot silently remain green.
await import('../../harmony/entry/src/test/ReceiverProgressFixture.mjs');
