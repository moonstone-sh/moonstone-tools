#!/usr/bin/env bash
# setup-test-env.sh — Source-able isolated Moonstone test environment
#
# Usage:
#   source scripts/setup-test-env.sh
#
# This modifies the current shell's environment variables directly.
# Clean up with: rm -rf "$TEST_ENV_DIR"

set -eu

# Detect if being sourced
if [ "${BASH_SOURCE:-}" = "$0" ]; then
    echo "Error: This script must be sourced, not executed."
    echo "  source ${BASH_SOURCE[0]}"
    exit 1
fi

# Resolve paths relative to this script's directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_DIR="$(dirname "$SCRIPT_DIR")"
MOONSTONE_ROOT="$(dirname "$TOOLS_DIR")/moonstone"

# ---------------------------------------------------------------------------
# 1. Allocate temp directory
# ---------------------------------------------------------------------------
export TEST_ENV_DIR="$(mktemp -d -t moonstone-test-XXXXXX)"
export TEST_MOONSTONE_HOME="$TEST_ENV_DIR/home"
export TEST_REGISTRY_PATH="$TEST_ENV_DIR/registry"
export MOONSTONE_HOME="$TEST_MOONSTONE_HOME"
export MOONSTONE_CONFIG="$TEST_ENV_DIR/config"
export MOONSTONE_DATA="$TEST_ENV_DIR/data"
export MOONSTONE_CACHE="$TEST_ENV_DIR/cache"
export XDG_CONFIG_HOME="$TEST_ENV_DIR/xdg/config"
export XDG_DATA_HOME="$TEST_ENV_DIR/xdg/data"
export XDG_CACHE_HOME="$TEST_ENV_DIR/xdg/cache"

mkdir -p "$MOONSTONE_HOME" "$MOONSTONE_CONFIG" "$MOONSTONE_DATA" "$MOONSTONE_CACHE"
mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME"

# ---------------------------------------------------------------------------
# 2. Write minimal config.toml (flat keys; nested tables crash resolve_moonstone)
# ---------------------------------------------------------------------------
cat > "$MOONSTONE_CONFIG/config.toml" << TOML
store = "${MOONSTONE_DATA}/store/v0"
cache = "${MOONSTONE_CACHE}"
shims = "${MOONSTONE_HOME}/shims"
downloads = "${MOONSTONE_CACHE}/downloads"

[[registries]]
name = "test-local"
url = "file://${TEST_REGISTRY_PATH}"
priority = 0
TOML

# ---------------------------------------------------------------------------
# 3. Populate local registry (copy + remap + synthetic ballad)
# ---------------------------------------------------------------------------
FIXTURE_REGISTRY="$TOOLS_DIR/fixtures/sandbox/registry"

cp -R "$FIXTURE_REGISTRY/" "$TEST_REGISTRY_PATH/"

# Remap package descriptors: lua -> testing/lua, luajit -> testing/luajit
for pkg_dir in "$TEST_REGISTRY_PATH/packages/"*; do
    [ -d "$pkg_dir" ] || continue
    basename_pkg="$(basename "$pkg_dir")"
    new_name=""
    case "$basename_pkg" in
        lua) new_name="testing/lua" ;;
        luajit) new_name="testing/luajit" ;;
    esac
    if [ -n "$new_name" ]; then
        mkdir -p "$(dirname "$TEST_REGISTRY_PATH/packages/${new_name}")"
        mv "$pkg_dir" "$TEST_REGISTRY_PATH/packages/${new_name}"
        # Rewrite only the first occurrence of name = "basename_pkg" (the [package] section)
        for ver_dir in "$TEST_REGISTRY_PATH/packages/${new_name}/"*; do
            [ -d "$ver_dir" ] || continue
            awk -v old="name = \"$basename_pkg\"" -v new="name = \"$new_name\"" 'BEGIN {done=0} !done && $0 ~ old {sub(old, new); done=1} {print}' "$ver_dir/package.toml" > "$ver_dir/package.toml.tmp" && mv "$ver_dir/package.toml.tmp" "$ver_dir/package.toml"
            # Fix relative blob paths after adding testing/ prefix
            perl -i -pe "s#\\.\\./\\.\\./\\.\\./blobs/#../../../../blobs/#" "$ver_dir/package.toml"
        done
    fi
done

# Rewrite index.toml
sed -i '' 's/name = "lua"/name = "testing\/lua"/g' "$TEST_REGISTRY_PATH/index.toml"
sed -i '' 's/name = "luajit"/name = "testing\/luajit"/g' "$TEST_REGISTRY_PATH/index.toml"
sed -i '' 's|descriptor = "packages/lua/|descriptor = "packages/testing/lua/|g' "$TEST_REGISTRY_PATH/index.toml"
sed -i '' 's|descriptor = "packages/luajit/|descriptor = "packages/testing/luajit/|g' "$TEST_REGISTRY_PATH/index.toml"

# Update registry.toml hash reference
if command -v b3sum >/dev/null 2>&1; then
    INDEX_HASH="$(b3sum --no-names "$TEST_REGISTRY_PATH/index.toml" | tr -d '[:space:]')"
    # Update the hash line in registry.toml (include closing quote in match)
    sed -i '' "s/hash = \"b3:[a-f0-9]*\"/hash = \"b3:${INDEX_HASH}\"/" "$TEST_REGISTRY_PATH/registry.toml"
    # Update bytes size
    INDEX_BYTES="$(stat -f%z "$TEST_REGISTRY_PATH/index.toml" 2>/dev/null || stat -c%s "$TEST_REGISTRY_PATH/index.toml" 2>/dev/null || echo 0)"
    sed -i '' "s/bytes = [0-9]*/bytes = ${INDEX_BYTES}/" "$TEST_REGISTRY_PATH/registry.toml"
fi

# ---------------------------------------------------------------------------
# 4. Generate minimal synthetic Ballad package
# ---------------------------------------------------------------------------
BALLAD_PKG_DIR="$TEST_REGISTRY_PATH/packages/testing/ballad/0.1.16"
mkdir -p "$BALLAD_PKG_DIR"

BALLAD_TMP="$TEST_ENV_DIR/ballad-synthetic"
mkdir -p "$BALLAD_TMP/bin" "$BALLAD_TMP/src"

cat > "$BALLAD_TMP/bin/ballad" << 'BINSH'
#!/usr/bin/env sh
exec lua "$(dirname "$0")/../src/main.lua" "$@"
BINSH
chmod +x "$BALLAD_TMP/bin/ballad"

cat > "$BALLAD_TMP/src/main.lua" << 'LUASRC'
-- Minimal synthetic Ballad for testing
print("ballad: synthetic test artifact")
LUASRC

# Create tarball
BALLAD_TAR_TMP="$TEST_ENV_DIR/ballad.tar.gz"
(cd "$BALLAD_TMP" && tar czf "$BALLAD_TAR_TMP" bin/ballad src/main.lua)

# Compute blake3 hash and shard path
BALLAD_HASH="$(b3sum --no-names "$BALLAD_TAR_TMP" | tr -d '[:space:]')"
BALLAD_HASH_SHORT="${BALLAD_HASH#b3:}"
BALLAD_BLOB_DIR="$TEST_REGISTRY_PATH/blobs/b3/${BALLAD_HASH_SHORT:0:2}/${BALLAD_HASH_SHORT:2:2}"
mkdir -p "$BALLAD_BLOB_DIR"
cp "$BALLAD_TAR_TMP" "$BALLAD_BLOB_DIR/${BALLAD_HASH_SHORT}.tar.gz"

cat > "$BALLAD_PKG_DIR/package.toml" << PKGTOML
[package]
name = "testing/ballad"
version = "0.1.16"
kind = "script"

[[artifacts]]
id = "native"
kind = "native"
target = "native"
url = "../../../../blobs/b3/${BALLAD_HASH_SHORT:0:2}/${BALLAD_HASH_SHORT:2:2}/${BALLAD_HASH_SHORT}.tar.gz"
hash = "b3:${BALLAD_HASH_SHORT}"
format = "tar.gz"

[artifacts.materialize]
type = "noop"

[[artifacts.provides]]
kind = "bin"
name = "ballad"
path = "bin/ballad"

[[artifacts.provides]]
kind = "script"
name = "ballad-export"
path = "src/main.lua"
PKGTOML

# Append ballad to index.toml
cat >> "$TEST_REGISTRY_PATH/index.toml" << IDXAPPEND

[[package]]
name = "testing/ballad"
version = "0.1.16"
kind = "script"
descriptor = "packages/testing/ballad/0.1.16/package.toml"
descriptor_hash = "b3:0000"
targets = ["native"]
IDXAPPEND

# Recompute index hash and bytes
if command -v b3sum >/dev/null 2>&1; then
    INDEX_HASH_NEW="$(b3sum --no-names "$TEST_REGISTRY_PATH/index.toml" | tr -d '[:space:]')"
    sed -i '' "s/hash = \"b3:[a-f0-9]*\"/hash = \"b3:${INDEX_HASH_NEW}\"/" "$TEST_REGISTRY_PATH/registry.toml"
    INDEX_BYTES_FINAL="$(stat -f%z "$TEST_REGISTRY_PATH/index.toml" 2>/dev/null || stat -c%s "$TEST_REGISTRY_PATH/index.toml" 2>/dev/null || echo 0)"
    sed -i '' "s/bytes = [0-9]*/bytes = ${INDEX_BYTES_FINAL}/" "$TEST_REGISTRY_PATH/registry.toml"
fi

# ---------------------------------------------------------------------------
# 4b. Recompute descriptor hashes for all packages
# ---------------------------------------------------------------------------
# Simple approach: set all descriptor_hash to 0000 (moonstone tolerates this for local registries)

# ---------------------------------------------------------------------------
# 5. Export convenience variables
# ---------------------------------------------------------------------------
export PATH="${MOONSTONE_ROOT}/zig-out/bin:$PATH"

# ---------------------------------------------------------------------------
# 6. Print banner
# ---------------------------------------------------------------------------
cat << BANNER

╔════════════════════════════════════════════════════════════════════════════╗
║                    Moonstone Isolated Test Environment                     ║
╠════════════════════════════════════════════════════════════════════════════╣
║  TEST_ENV_DIR       : ${TEST_ENV_DIR}                    ║
║  MOONSTONE_HOME     : ${MOONSTONE_HOME}                  ║
║  TEST_REGISTRY_PATH : ${TEST_REGISTRY_PATH}              ║
╠════════════════════════════════════════════════════════════════════════════╣
║  Quick-start:                                                              ║
║    moon init \${TEST_ENV_DIR}/test-project --name test-app --no-sync       ║
║    moon add testing/lua@5.4.7                                            ║
║    moon add testing/ballad                                               ║
║    moon sync                                                               ║
╠════════════════════════════════════════════════════════════════════════════╣
║  Clean up when done:                                                       ║
║    rm -rf "\$TEST_ENV_DIR"                                                 ║
╚════════════════════════════════════════════════════════════════════════════╝

BANNER
