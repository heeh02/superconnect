# Security policy

Do not report exploitable vulnerabilities in a public issue. Contact the maintainer privately
at support@superconnect.geminihe.org so credentials, protocol traces and reproduction details remain restricted.

High-priority areas include authentication, pairing secrets, record keys/nonces/counters, FFI memory
safety, asynchronous effect completion, input ownership, signing identities and update provenance.
Reports should identify an exact source SHA, affected platform/version and the smallest safe
reproduction. Never attach private keys, profiles, raw device serials or unredacted user data.

P0 and P1 fixes require a dedicated topic branch, failure-injection regression test, independent
Core/security plus platform/QA review, and fixed-SHA evidence before integration. A secret or signing
key exposure also requires immediate revocation and artifact/store impact analysis.

Supported release versions and response timelines will be published before the first production
release. Until then, no source snapshot should be interpreted as a supported security release.
