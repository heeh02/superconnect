#!/bin/zsh
set -eu

if (( $# == 0 )); then
  print -u2 -- "usage: with-apple-toolchain.sh <command...>"
  exit 64
fi

if [[ -n "${SC_DEVELOPER_DIR:-}" ]]; then
  candidates=("$SC_DEVELOPER_DIR")
else
  candidates=(
    "/Applications/Xcode.app/Contents/Developer"
    "/Applications/Xcode-beta.app/Contents/Developer"
  )
fi

for developer_dir in "${candidates[@]}"; do
  xctest="$developer_dir/Platforms/MacOSX.platform/Developer/Library/Frameworks/XCTest.framework"
  if [[ -d "$xctest" ]]; then
    export DEVELOPER_DIR="$developer_dir"
    unset SDKROOT
    exec "$@"
  fi
done

print -u2 -- "apple_toolchain_missing_xctest: no full Xcode with macOS XCTest was found"
exit 69
