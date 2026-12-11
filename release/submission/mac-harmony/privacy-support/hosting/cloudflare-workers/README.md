# Cloudflare Workers static hosting

This directory contains the provider-specific response-header input for the public Superconnect
site. It does not contain credentials, a Worker script or a deployment token. The generic website
pack remains provider-neutral.

Build and verify a create-only upload directory from an approved `OFFLINE_READY` pack:

```sh
python3 tools/cloudflare_static_deployment.py generate \
  --pack /private/path/to/approved-public-pack \
  --output /private/path/to/cloudflare-upload
python3 tools/cloudflare_static_deployment.py check \
  --pack /private/path/to/approved-public-pack \
  --deployment /private/path/to/cloudflare-upload
```

Upload the generated directory to the `superconnect-site` Workers Static Assets project. The
Workers preview must keep `X-Robots-Tag: noindex`; the production custom domain is switched only
after the preview and custom domain return the exact approved public bytes and required headers.
Creating a project, attaching a custom domain and removing the existing Tunnel are separate
external actions. Keep the Tunnel available until the custom-domain cutover and rollback check pass.
