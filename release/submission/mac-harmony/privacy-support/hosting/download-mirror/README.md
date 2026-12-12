# Superconnect preview download mirror

This historical mirror configuration uses `https://downloads.geminihe.org`. Its allowlist covers only
the old GitHub v0.2.2 files. Current downloads link to GitHub Releases.
Do not reuse a versioned filename for different bytes.

`nginx.conf` and `rate-limit.conf` are example origin settings. Replace the tunnel ID and credential-file path before using `cloudflared.yml`; its credential JSON stays outside Git. The TLS origin
name matches the existing certificate, and certificate verification is enabled.

Nginx trusts `CF-Connecting-IP` only from the loopback connector. The limiter uses the resulting
client address: 30 requests/minute with a burst of 5, returning 429. APK, both Mac DMGs, the retained
Mac ZIPs and source ZIP are covered. The public website links to the versioned release notes.
This is origin protection; Cloudflare edge WAF/rate-limit configuration
has not been verified or enabled by this delivery. The available DNS token cannot manage it.

Deploy only after preserving the current configuration, running `nginx -t`, and checking HTTPS
bytes against the GitHub checksums. Reload Nginx after the syntax check. Do not change the existing production Tunnel or share its credentials.

The October 3, 2026 verification downloaded all 10 release files through the edge and matched
their hashes; four large-file Range requests returned 206. A bounded origin probe returned six
206 responses and six 429 responses. Raw logs and credentials remain in private evidence storage.
