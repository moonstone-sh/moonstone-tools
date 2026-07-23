#!/usr/bin/env bash
set -euo pipefail

VERSION=${1:-${RUNTIME_VERSION:-}}
ROOT=${2:-${LOVE_RUNTIME_ROOTS:-}}
PUBLISH=${PUBLISH:-0}

if [[ -z "$VERSION" || -z "$ROOT" ]]; then
  cat >&2 <<'EOF'
Usage: package-love-matrix.sh <version> <prepared-roots-dir>

Expected prepared root directories:
  <prepared-roots-dir>/x86_64-freebsd
  <prepared-roots-dir>/aarch64-freebsd
  <prepared-roots-dir>/x86_64-linux-gnu
  <prepared-roots-dir>/aarch64-linux-gnu
  <prepared-roots-dir>/x86_64-linux-musl
  <prepared-roots-dir>/aarch64-linux-musl
  <prepared-roots-dir>/x86_64-macos
  <prepared-roots-dir>/aarch64-macos

Set PUBLISH=1 to publish after packaging.
EOF
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGETS=(
  x86_64-freebsd
  aarch64-freebsd
  x86_64-linux-gnu
  aarch64-linux-gnu
  x86_64-linux-musl
  aarch64-linux-musl
  x86_64-macos
  aarch64-macos
)

ARGS=(--version "$VERSION")
for target in "${TARGETS[@]}"; do
  source_dir="$ROOT/$target"
  if [[ ! -e "$source_dir" ]]; then
    echo "error: missing prepared LÖVE root for $target: $source_dir" >&2
    exit 1
  fi
  ARGS+=(--target "$target" --source "$target=$source_dir")
done

if [[ "$PUBLISH" == "1" ]]; then
  ARGS+=(--publish)
fi

exec python3 "$SCRIPT_DIR/package-love-runtime.py" "${ARGS[@]}"
