#!/usr/bin/env python3
"""Open a Harmony PKCS12 private-key entry with framed stdin secrets."""

from __future__ import annotations

import os
import re
import stat
import subprocess
import tempfile
from pathlib import Path
from typing import NoReturn

from harmony_release_build.materials import wipe_secret_file


SHA256_RE = re.compile(r"^[0-9a-f]{64}$")


class Pkcs12VerifierError(Exception):
    pass


def reject(detail: str) -> NoReturn:
    raise Pkcs12VerifierError(detail)


def _regular_java(path: Path) -> None:
    try:
        status = path.lstat()
    except OSError:
        reject("official Java runtime is unavailable")
    if path.is_symlink() or not stat.S_ISREG(status.st_mode) or not os.access(path, os.X_OK):
        reject("official Java runtime must be an executable regular non-symlink file")


PKCS12_PROBE_SOURCE = """\
import java.io.InputStream;
import java.io.DataInputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.charset.StandardCharsets;
import java.nio.charset.CharsetDecoder;
import java.nio.ByteBuffer;
import java.nio.CharBuffer;
import java.security.Key;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.cert.Certificate;
import java.util.Arrays;
import java.util.HexFormat;

class SuperconnectPkcs12Probe {
    private static char[] readPassword(DataInputStream input) throws Exception {
        int length = input.readInt();
        if (length < 1 || length > 65536) throw new IllegalArgumentException("invalid secret frame");
        byte[] raw = input.readNBytes(length);
        if (raw.length != length) throw new IllegalArgumentException("truncated secret frame");
        try {
            CharsetDecoder decoder = StandardCharsets.UTF_8.newDecoder();
            CharBuffer decoded = decoder.decode(ByteBuffer.wrap(raw));
            char[] password = new char[decoded.remaining()];
            decoded.get(password);
            if (decoded.hasArray()) Arrays.fill(decoded.array(), '\0');
            return password;
        } finally {
            Arrays.fill(raw, (byte)0);
        }
    }
    public static void main(String[] args) throws Exception {
        DataInputStream secretInput = new DataInputStream(System.in);
        char[] storePassword = null;
        char[] keyPassword = null;
        try {
            storePassword = readPassword(secretInput);
            keyPassword = readPassword(secretInput);
            KeyStore store = KeyStore.getInstance("PKCS12");
            try (InputStream input = Files.newInputStream(Path.of(args[0]))) {
                store.load(input, storePassword);
            }
            Key key = store.getKey(args[1], keyPassword);
            Certificate certificate = store.getCertificate(args[1]);
            if (!(key instanceof PrivateKey) || certificate == null) System.exit(2);
            byte[] digest = MessageDigest.getInstance("SHA-256").digest(certificate.getEncoded());
            System.out.print(HexFormat.of().formatHex(digest));
        } finally {
            if (storePassword != null) Arrays.fill(storePassword, '\0');
            if (keyPassword != null) Arrays.fill(keyPassword, '\0');
        }
    }
}
"""


def _frame(store_raw: bytearray, key_raw: bytearray) -> bytearray:
    framed = bytearray()
    framed.extend(len(store_raw).to_bytes(4, "big"))
    framed.extend(store_raw)
    framed.extend(len(key_raw).to_bytes(4, "big"))
    framed.extend(key_raw)
    return framed


class StdinPkcs12Verifier:
    def __init__(self, java: Path) -> None:
        self.java = java

    def verify_bytes(
        self, store: Path, alias: str, store_password: bytearray, key_password: bytearray
    ) -> str:
        _regular_java(self.java)
        with tempfile.TemporaryDirectory(prefix="sc-harmony-pkcs12-verify-") as directory:
            root = Path(directory).resolve()
            root.chmod(0o700)
            source = root / "SuperconnectPkcs12Probe.java"
            source.write_text(PKCS12_PROBE_SOURCE, encoding="utf-8")
            source.chmod(0o600)
            secret_input = _frame(store_password, key_password)
            environment = {
                "HOME": str(root), "TMPDIR": str(root), "LANG": "C", "LC_ALL": "C",
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            }
            stdout_path, stderr_path = root / "probe.stdout", root / "probe.stderr"
            try:
                with stdout_path.open("xb") as stdout, stderr_path.open("xb") as stderr:
                    os.fchmod(stdout.fileno(), 0o600)
                    os.fchmod(stderr.fileno(), 0o600)
                    completed = subprocess.run(
                        [str(self.java), str(source), str(store), alias],
                        check=False, stdout=stdout, stderr=stderr, input=secret_input,
                        timeout=30, env=environment, close_fds=True,
                    )
            except (OSError, subprocess.TimeoutExpired):
                for path in (stdout_path, stderr_path):
                    if path.exists():
                        wipe_secret_file(path)
                reject("official PKCS12 private-key probe could not execute")
            finally:
                for index in range(len(secret_input)):
                    secret_input[index] = 0
            output = bytearray(stdout_path.stat().st_size)
            try:
                with stdout_path.open("rb", buffering=0) as stdout:
                    count = stdout.readinto(output)
                if (
                    completed.returncode != 0 or count != 64
                    or any(byte not in b"0123456789abcdef" for byte in output)
                ):
                    digest = ""
                else:
                    digest = output.decode("ascii")
            finally:
                for index in range(len(output)):
                    output[index] = 0
                wipe_secret_file(stdout_path)
                wipe_secret_file(stderr_path)
            if not SHA256_RE.fullmatch(digest):
                reject("PKCS12 alias is not a usable pinned private-key entry")
            return digest
