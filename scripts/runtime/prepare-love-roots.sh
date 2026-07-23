#!/usr/bin/env bash
set -euo pipefail

VERSION=${1:-${RUNTIME_VERSION:-}}
OUT_ROOT=${2:-${LOVE_RUNTIME_ROOTS:-}}
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOWNLOAD_DIR=${LOVE_DOWNLOAD_DIR:-"$SCRIPT_DIR/src/love-$VERSION"}
ALLOW_MISSING=${ALLOW_MISSING:-0}

DEFAULT_TARGETS=(
  x86_64-freebsd
  aarch64-freebsd
  x86_64-linux-gnu
  aarch64-linux-gnu
  x86_64-linux-musl
  aarch64-linux-musl
  x86_64-macos
  aarch64-macos
)

TARGETS_STR=${TARGETS:-"${DEFAULT_TARGETS[*]}"}
# shellcheck disable=SC2206
TARGETS_ARR=($TARGETS_STR)

usage() {
  cat >&2 <<'EOF'
Usage: prepare-love-roots.sh <version> <out-root>

Creates prepared LÖVE runtime roots consumable by package-love-matrix.sh.

Default targets:
  x86_64-freebsd aarch64-freebsd
  x86_64-linux-gnu aarch64-linux-gnu
  x86_64-linux-musl aarch64-linux-musl
  x86_64-macos aarch64-macos

Output shape:
  <out-root>/<target>/bin/love

Built-in source support:
  x86_64-macos, aarch64-macos  downloads official love-<version>-macos.zip
  x86_64-linux-gnu             downloads official love-<version>-x86_64.AppImage

For targets without official upstream binaries, provide a local root/archive/AppImage with:
  LOVE_SOURCE_<TARGET>=/path/or/url

Target env var names use uppercase and underscores, for example:
  LOVE_SOURCE_X86_64_FREEBSD=/path/to/freebsd-x86_64-root
  LOVE_SOURCE_AARCH64_LINUX_MUSL=/path/to/aarch64-musl-root

Optional env:
  TARGETS="x86_64-macos x86_64-linux-gnu"  only prepare selected targets
  ALLOW_MISSING=1                            skip targets without a source
  LOVE_DOWNLOAD_DIR=/tmp/love-downloads       cache downloads elsewhere

Examples:
  moon run runtime-prepare-love-roots -- 11.5 ./love-roots
  TARGETS="x86_64-macos x86_64-linux-gnu" moon run runtime-prepare-love-roots -- 11.5 ./love-roots
  LOVE_SOURCE_X86_64_FREEBSD=/tmp/love-freebsd moon run runtime-prepare-love-roots -- 11.5 ./love-roots
EOF
}

if [[ -z "$VERSION" || -z "$OUT_ROOT" ]]; then
  usage
  exit 2
fi

mkdir -p "$OUT_ROOT" "$DOWNLOAD_DIR"

sanitize_target() {
  printf '%s' "$1" | tr '[:lower:]-' '[:upper:]_' | tr -c 'A-Z0-9_' '_'
}

source_env_for_target() {
  local key
  key="LOVE_SOURCE_$(sanitize_target "$1")"
  printf '%s' "${!key:-}"
}

url_env_for_target() {
  local key
  key="LOVE_URL_$(sanitize_target "$1")"
  printf '%s' "${!key:-}"
}

default_url_for_target() {
  local target=$1
  local base="https://github.com/love2d/love/releases/download/$VERSION"
  case "$target" in
    x86_64-macos|aarch64-macos)
      printf '%s/love-%s-macos.zip' "$base" "$VERSION"
      ;;
    x86_64-linux-gnu)
      printf '%s/love-%s-x86_64.AppImage' "$base" "$VERSION"
      ;;
    *)
      return 1
      ;;
  esac
}

fetch_url() {
  local url=$1
  local dest="$DOWNLOAD_DIR/${url##*/}"
  if [[ ! -f "$dest" ]]; then
    echo "Fetching $url"
    curl -L --fail --retry 3 -o "$dest" "$url"
  fi
  printf '%s' "$dest"
}

copy_root() {
  local src=$1
  local dest=$2
  mkdir -p "$dest"
  if command -v rsync >/dev/null 2>&1; then
    rsync -a --delete "$src"/ "$dest"/
  else
    rm -rf "$dest"
    mkdir -p "$dest"
    cp -R "$src"/. "$dest"/
  fi
}

link_app_bundle() {
  local app=$1
  local dest=$2
  local app_name="$(basename "$app")"
  mkdir -p "$dest/libexec" "$dest/bin"
  rm -rf "$dest/libexec/$app_name" "$dest/bin/love"
  cp -R "$app" "$dest/libexec/$app_name"
  local love_exec="$dest/libexec/$app_name/Contents/MacOS/love"
  if [[ ! -x "$love_exec" ]]; then
    love_exec=$(find "$dest/libexec/$app_name/Contents/MacOS" -maxdepth 1 -type f -perm +111 2>/dev/null | head -n 1 || true)
  fi
  if [[ -z "$love_exec" || ! -e "$love_exec" ]]; then
    echo "error: could not find executable in $app" >&2
    return 1
  fi
  ln -s "../libexec/$app_name/Contents/MacOS/$(basename "$love_exec")" "$dest/bin/love"
}

prepare_from_appimage() {
  local image=$1
  local dest=$2
  mkdir -p "$dest/bin"
  rm -f "$dest/bin/love"
  cp "$image" "$dest/bin/love"
  chmod +x "$dest/bin/love"
}

prepare_from_archive() {
  local archive=$1
  local dest=$2
  local tmp
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' RETURN
  case "$archive" in
    *.zip)
      unzip -q "$archive" -d "$tmp"
      ;;
    *.tar.gz|*.tgz)
      tar -xzf "$archive" -C "$tmp"
      ;;
    *.tar.xz)
      tar -xJf "$archive" -C "$tmp"
      ;;
    *.AppImage)
      prepare_from_appimage "$archive" "$dest"
      return 0
      ;;
    *)
      echo "error: unsupported archive: $archive" >&2
      return 1
      ;;
  esac

  local app
  app=$(find "$tmp" -maxdepth 3 -name '*.app' -type d | head -n 1 || true)
  if [[ -n "$app" ]]; then
    link_app_bundle "$app" "$dest"
    return 0
  fi

  local root_with_bin
  root_with_bin=$(find "$tmp" -type f \( -name love -o -name love.exe \) -path '*/bin/*' -print | head -n 1 || true)
  if [[ -n "$root_with_bin" ]]; then
    local root="${root_with_bin%/bin/*}"
    copy_root "$root" "$dest"
    chmod +x "$dest/bin/love" 2>/dev/null || true
    return 0
  fi

  local executable
  executable=$(find "$tmp" -type f \( -name love -o -name love.exe \) -print | head -n 1 || true)
  if [[ -n "$executable" ]]; then
    mkdir -p "$dest/bin"
    cp "$executable" "$dest/bin/love"
    chmod +x "$dest/bin/love"
    return 0
  fi

  echo "error: could not find a LÖVE executable in $archive" >&2
  return 1
}

prepare_from_source() {
  local source=$1
  local dest=$2
  rm -rf "$dest"
  mkdir -p "$dest"

  if [[ "$source" == http://* || "$source" == https://* ]]; then
    source=$(fetch_url "$source")
  fi

  if [[ -d "$source" ]]; then
    if [[ "$source" == *.app ]]; then
      link_app_bundle "$source" "$dest"
    elif [[ -x "$source/bin/love" || -f "$source/bin/love" ]]; then
      copy_root "$source" "$dest"
      chmod +x "$dest/bin/love" 2>/dev/null || true
    else
      local app
      app=$(find "$source" -maxdepth 3 -name '*.app' -type d | head -n 1 || true)
      if [[ -n "$app" ]]; then
        link_app_bundle "$app" "$dest"
      else
        echo "error: directory source does not contain bin/love or .app: $source" >&2
        return 1
      fi
    fi
  elif [[ -f "$source" ]]; then
    prepare_from_archive "$source" "$dest"
  else
    echo "error: source not found: $source" >&2
    return 1
  fi

  if [[ ! -e "$dest/bin/love" ]]; then
    echo "error: prepared root missing bin/love: $dest" >&2
    return 1
  fi
}

missing=()
for target in "${TARGETS_ARR[@]}"; do
  source="$(source_env_for_target "$target")"
  if [[ -z "$source" ]]; then
    source="$(url_env_for_target "$target")"
  fi
  if [[ -z "$source" ]]; then
    if source="$(default_url_for_target "$target")"; then
      :
    else
      if [[ "$ALLOW_MISSING" == "1" ]]; then
        echo "Skipping $target: no default source and no LOVE_SOURCE_$(sanitize_target "$target")"
        continue
      fi
      missing+=("$target")
      continue
    fi
  fi

  echo "Preparing $target from $source"
  prepare_from_source "$source" "$OUT_ROOT/$target"
  echo "Prepared $OUT_ROOT/$target"
done

if [[ ${#missing[@]} -gt 0 ]]; then
  echo "error: missing sources for targets:" >&2
  for target in "${missing[@]}"; do
    echo "  $target: set LOVE_SOURCE_$(sanitize_target "$target")=/path/to/prepared-root-or-archive" >&2
  done
  echo "Set ALLOW_MISSING=1 to prepare only targets with known/default sources." >&2
  exit 1
fi

echo "Prepared LÖVE roots in $OUT_ROOT"
