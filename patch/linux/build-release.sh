#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "$0")"
root=$(cd ../.. && pwd -P)
release="$root/release"
name=B850AIGA-RAM-FAN-PatchFix.tar.gz
bin=ram-fan-virtual-temp

cargo fmt --check
cargo check --frozen
cargo test --frozen
cargo clippy --frozen --all-targets -- -D warnings
cargo build --frozen --release --target-dir target --target x86_64-unknown-linux-gnu

mkdir -p "$release"
stage=$(mktemp -d "$release/.linux.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
install -m755 "target/x86_64-unknown-linux-gnu/release/$bin" "$stage/$bin"
install -m644 "$bin.service" INSTALL.md "$root/README.md" "$root/LICENSE" "$stage/"
files=("$bin" "$bin.service" INSTALL.md README.md LICENSE)
tar -czf "$stage/$name" -C "$stage" "${files[@]}"
tar -dzf "$stage/$name" -C "$stage" "${files[@]}"
mv -fT "$stage/$name" "$release/$name"
sha256sum "$release/$name"
