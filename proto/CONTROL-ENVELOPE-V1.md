# Portable CONTROL envelope authority v1

`control-envelope-types-v1.json` is the single source for portable CONTROL message-kind numbers.
Rust parses and validates the JSON `type`; platform adapters receive only the generated numeric kind
and typed identity fields. Unknown, historical and malformed envelopes do not produce a valid event.
The additive `claim_kind` ABI may expose the active kind of a syntactically valid but
payload-invalid envelope solely so a replaceable diagnostic can record a typed rejection. A claim
does not authorize effects, state changes or payload access; unknown, legacy, duplicate-key and
syntactically malformed JSON remain unclaimed.

Regenerate bindings after an intentional kind-table change:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 tools/generate-control-envelope-bindings.py
```

This table changes routing authority only. It does not replace the existing message-specific Rust
codecs, reducers, or operation completion contracts. A new message kind must add strict Rust
validation and shared positive/negative vectors before it can be routed by a platform.

The v1 ABI addition is additive: it exports one strict type-claim function, one typed envelope decoder plus bounded typed codecs
for caps updates, text, errors, video epochs and private UDP acknowledgements. No existing symbol,
enum value or struct layout changes. Regenerate the complete target-qualified ABI manifests with
`PYTHONDONTWRITEBYTECODE=1 python3 tools/core_abi_manifest.py generate-set`; the resulting full and
minimal identities intentionally change because both variants expose these new symbols and records.
