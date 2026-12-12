# Superconnect website, privacy and support pack

The static website contains product, support, privacy and open source information.
Windows x64 and Android arm64 preview notes link to GitHub Releases. The earlier
v0.2.2 Mac and Android preview is labeled separately. No service login is needed.

Refresh the manifest after reviewing the template, LICENSE, docs/PRIVACY.md or
docs/SUPPORT.md. This command checks the content before replacing the tracked manifest.

```sh
python3 tools/generate-privacy-support-pack.py --refresh-template
```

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
  --support-email "$SC_RESPONSIVE_SUPPORT_EMAIL"
python3 tools/check-privacy-support-pack.py \
  --require-offline-ready /absolute/path/to/privacy-support-offline-ready
```

Run the generator without arguments to validate the template. A new output directory with
both publication inputs is required for `OFFLINE_READY`. This status verifies local content
only. Public reachability and mailbox response require separate evidence. No command here
publishes the website or changes the production domain.

## Private project panel

[The private project panel](project-private/README.md) projects an immutable audit snapshot into a
local, read-only dashboard. It is outside the public pack and remains private until the complete
data, images, attachments and origin have verified access control.
