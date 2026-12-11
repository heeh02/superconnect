#!/usr/bin/env bash
# Install the content-pinned ripgrep declared by release/TOOLCHAINS.lock.json.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOCK="$ROOT/release/TOOLCHAINS.lock.json"
if [[ $# -ne 1 || "$1" != /* ]]; then
  printf 'usage: install-pinned-ripgrep.sh /absolute/new-output-directory\n' >&2
  exit 64
fi
OUTPUT="$1"
[[ ! -e "$OUTPUT" && ! -L "$OUTPUT" && -d "$(dirname "$OUTPUT")" ]] || {
  printf 'pinned_ripgrep_output_must_be_new\n' >&2
  exit 1
}

case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=aarch64-apple-darwin ;;
  Darwin:x86_64) target=x86_64-apple-darwin ;;
  *) printf 'pinned_ripgrep_platform_unsupported\n' >&2; exit 73 ;;
esac

metadata="$(/usr/bin/python3 - "$LOCK" "$target" <<'PY'
import json
import re
import sys
from pathlib import Path

lock = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
component = lock["components"]["ripgrep"]
asset = component["assets"][sys.argv[2]]
version = component["version"]
base = component["releaseBaseUrl"]
name = asset["name"]
archive = asset["archiveSha256"]
binary = asset["binarySha256"]
if component["status"] != "PINNED" or version != "14.1.1":
    raise SystemExit("pinned_ripgrep_lock_version")
if base != f"https://github.com/BurntSushi/ripgrep/releases/download/{version}":
    raise SystemExit("pinned_ripgrep_lock_url")
if name != f"ripgrep-{version}-{sys.argv[2]}.tar.gz":
    raise SystemExit("pinned_ripgrep_lock_asset")
if not all(re.fullmatch(r"[0-9a-f]{64}", value) for value in (archive, binary)):
    raise SystemExit("pinned_ripgrep_lock_digest")
print("\t".join((version, base, name, archive, binary)))
PY
)"
IFS=$'\t' read -r version base name archive_sha binary_sha <<< "$metadata"

STAGE="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/sc-ripgrep.XXXXXX")"
OUTPUT_OWNED=0
cleanup() {
  /bin/rm -rf -- "$STAGE"
  if [[ "$OUTPUT_OWNED" -eq 1 && -d "$OUTPUT" && ! -L "$OUTPUT" ]]; then
    /bin/rm -rf -- "$OUTPUT"
  fi
}
trap cleanup EXIT
/usr/bin/curl --fail --location --silent --show-error \
  --output "$STAGE/$name" "$base/$name"
actual_archive="$(/usr/bin/shasum -a 256 "$STAGE/$name" | /usr/bin/awk '{print $1}')"
[[ "$actual_archive" == "$archive_sha" ]] || {
  printf 'pinned_ripgrep_archive_sha256_mismatch\n' >&2; exit 1
}
/usr/bin/tar -xzf "$STAGE/$name" -C "$STAGE"
SOURCE="$STAGE/${name%.tar.gz}/rg"
[[ -f "$SOURCE" && -x "$SOURCE" && ! -L "$SOURCE" ]] || {
  printf 'pinned_ripgrep_binary_missing\n' >&2; exit 1
}
actual_binary="$(/usr/bin/shasum -a 256 "$SOURCE" | /usr/bin/awk '{print $1}')"
[[ "$actual_binary" == "$binary_sha" ]] || {
  printf 'pinned_ripgrep_binary_sha256_mismatch\n' >&2; exit 1
}
version_line="$("$SOURCE" --version | /usr/bin/sed -n '1p')"
[[ "$version_line" == "ripgrep $version"* ]] || {
  printf 'pinned_ripgrep_version_mismatch\n' >&2; exit 1
}
/bin/mkdir "$OUTPUT"
OUTPUT_OWNED=1
/bin/cp "$SOURCE" "$OUTPUT/rg"
/bin/chmod 755 "$OUTPUT/rg"
OUTPUT_OWNED=0
printf 'pinned_ripgrep_ready target=%s archiveSha256=%s binarySha256=%s\n' \
  "$target" "$archive_sha" "$binary_sha"
