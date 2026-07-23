#!/usr/bin/env bash
set -euo pipefail

# Usage: ./complete-flow.sh [token]
#
# Set LUA_PACKAGE_VERSION and LUA_SOURCE_VERSION together to package a
# Moonstone Lua runtime revision from a different upstream Lua release.

TOKEN=${1:-${MOONSTONE_PUBLISH_TOKEN:-${MOONSTONE_TOKEN:-}}}
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LUA_PACKAGE_VERSION=${LUA_PACKAGE_VERSION:-5.1.5}

"$SCRIPT_DIR/setup-env.sh"

# Targets matching moonstone/build.zig
TARGETS=(
    "aarch64-macos"
    "x86_64-linux-gnu"
    "x86_64-linux-musl"
    "aarch64-linux-gnu"
    "aarch64-linux-musl"
    "x86_64-macos"
    "x86_64-freebsd"
    "aarch64-freebsd"
    "riscv64-linux-gnu"
)

# Runtimes to build
# Format: "name version"
RUNTIMES=(
    "lua $LUA_PACKAGE_VERSION"
    "lua 5.4.7"
    "lua 5.5.0"
    "luajit 2.1.0"
)

for runtime in "${RUNTIMES[@]}"; do
    read -r NAME VERSION <<< "$runtime"
    echo "================================================================================"
    echo " PROCESSING $NAME $VERSION"
    echo "================================================================================"

    failed_targets=()
    for TARGET in "${TARGETS[@]}"; do
        # LuaJIT skipping for riscv64
        if [[ "$NAME" == "luajit" ]] && [[ "$TARGET" == *"riscv64"* ]]; then
            echo "Skipping $NAME for $TARGET (unsupported)"
            continue
        fi

        echo "--- Building for $TARGET ---"
        if [[ "$NAME" == "lua" && "$VERSION" == "$LUA_PACKAGE_VERSION" ]]; then
            build_runtime=(env "LUA_SOURCE_VERSION=${LUA_SOURCE_VERSION:-}" "$SCRIPT_DIR/fetch-compile.sh" "$NAME" "$VERSION" "$TARGET")
        else
            build_runtime=("$SCRIPT_DIR/fetch-compile.sh" "$NAME" "$VERSION" "$TARGET")
        fi
        if ! "${build_runtime[@]}"; then
            failed_targets+=("$TARGET")
        fi
    done

    if [[ ${#failed_targets[@]} -gt 0 ]]; then
        echo "Refusing to publish $NAME $VERSION: one or more required builds failed." >&2
        printf '  %s\n' "${failed_targets[@]}" >&2
        exit 1
    fi

    if [[ -n "$TOKEN" ]]; then
        echo "--- Publishing to Moonstone ---"
        "$SCRIPT_DIR/publish-to-moonstone-sh.sh" "$NAME" "$VERSION" "$TOKEN" || {
            RET=$?
            if [[ $RET -eq 56 ]]; then
                echo "Warning: Version $VERSION of $NAME might already exist or there was a communication error (Exit 56). Continuing..."
            else
                echo "Error: Publish failed with exit code $RET."
                exit $RET
            fi
        }
    else
        echo "Skipping publish (no token provided)."
    fi
done

echo "All tasks complete."
