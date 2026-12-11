# AppGallery public trust anchor

`huawei-cbg-root-ca-g2-public.txt` contains the PEM-encoded public Huawei CBG Root CA G2 certificate
linked by the current HarmonyOS IAP verification contract. The `.txt` suffix deliberately keeps
this public trust anchor separate from the repository-wide ignored signing-material extensions; it
is public verification material, not a signing key.

- Official source: <https://pki.consumer.huawei.com/ca/cer/RootCaG2Ecdsa.cer>
- Retrieved through HTTPS with redirects enabled: 2026-08-28
- Subject and issuer: `C=CN, O=Huawei, OU=Huawei CBG, CN=Huawei CBG Root CA G2`
- Validity: 2020-03-16 03:04:39 UTC through 2049-03-16 03:04:39 UTC
- DER SHA-256: `df21a3c09f7954579305f85c64f80cad86f79853ee3a887c1dec95d218df3a37`

Reproduce the DER identity outside the repository:

```bash
curl -fsSL https://pki.consumer.huawei.com/ca/cer/RootCaG2Ecdsa.cer |
  openssl x509 -outform DER |
  shasum -a 256
```

Any trust-anchor update requires the official source, the new DER hash, certificate metadata,
semantic explanation, local chain-negative tests and independent security review. The presence of
this root does not prove certificate revocation status or a live Huawei response.
