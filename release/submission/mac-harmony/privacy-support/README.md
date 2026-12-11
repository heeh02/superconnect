# Superconnect website, privacy and support pack

This directory contains the reproducible static product website and its legal/support pages.
The directory name retains the earlier Mac/Harmony Store submission context; the public homepage
separately describes the published v0.2.1 Mac-source/Android-APK FOSS preview and the planned
Standard commercial scope. The template alone does not prove that a URL is live or a mailbox is monitored.

The paid Store submission baseline is not the product ceiling. The product direction remains
five-platform source/receiver interoperability; only the v0.2.1 source and APK release is linked
as downloadable today, with its device evidence and update limitations stated on the page.

Validate the committed placeholder template:

```sh
python3 tools/check-privacy-support-pack.py \
  release/submission/mac-harmony/privacy-support/template
```

Generate a deterministic publishable copy only after the public HTTPS base URL and monitored
support mailbox are known:

```sh
python3 tools/generate-privacy-support-pack.py \
  --output /absolute/path/to/privacy-support-offline-ready \
  --base-url "$SC_PUBLIC_HTTPS_BASE_URL" \
  --support-email "$SC_RESPONSIVE_SUPPORT_EMAIL" \
  --license-origin "$SC_COMMERCIAL_SERVICE_ORIGIN"
python3 tools/check-privacy-support-pack.py \
  --require-offline-ready /absolute/path/to/privacy-support-offline-ready
```

Running the generator without publication inputs validates the committed `TEMPLATE`; it never
reports `OFFLINE_READY`. The generator can produce only `OFFLINE_READY`, meaning the local static
content is complete while public reachability and mailbox response remain `NOT_EXECUTED`. `READY`
is reserved for the independent external-evidence gate and is deliberately rejected here.

## Direct update publication integration

The operator maintains the publication handoff and artifact history outside this source tree.
The canonical Direct release profile is supplied by G2 before implementation; no update feed or
public package is created by this preparation document.

## Private project panel

[The private project panel](project-private/README.md) projects an immutable audit snapshot into a
local, read-only dashboard. It is outside the public pack and remains private until the complete
data, images, attachments and origin have verified access control.
