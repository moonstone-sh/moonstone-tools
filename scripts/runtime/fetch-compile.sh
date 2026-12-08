#!/usr/bin/env bash
set -euo pipefail

# Usage: ./fetch-compile.sh <name> <package-version> <target>
# Example: ./fetch-compile.sh lua 5.4.7 x86_64-linux-musl
#
# Set LUA_SOURCE_VERSION to package a Moonstone runtime revision from a
# different upstream Lua release (for example, 5.1.6 from Lua 5.1.5).

NAME=$1
VERSION=$2
TARGET=$3
SOURCE_VERSION=${LUA_SOURCE_VERSION:-$VERSION}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$SCRIPT_DIR/src"
OUT_DIR="$SCRIPT_DIR/out/$NAME-$VERSION-$TARGET"
ARTIFACTS_DIR="$SCRIPT_DIR/artifacts"

mkdir -p "$SRC_DIR" "$OUT_DIR" "$ARTIFACTS_DIR"

# 1. Fetch Source
case "$NAME" in
    lua)
        URL="https://www.lua.org/ftp/lua-$SOURCE_VERSION.tar.gz"
        if [[ "$SOURCE_VERSION" == *"work"* ]]; then
            URL="https://www.lua.org/work/lua-$SOURCE_VERSION.tar.gz"
        fi
        ;;
    luajit)
        if [[ -n "${LUAJIT_SOURCE_URL:-}" ]]; then
            URL="$LUAJIT_SOURCE_URL"
        elif [[ "$VERSION" == "2.1" ]] || [[ "$VERSION" == "2.1.0" ]]; then
            URL="https://github.com/LuaJIT/LuaJIT/archive/refs/heads/v2.1.tar.gz"
            TAR_NAME="LuaJIT-2.1.tar.gz"
        else
            URL="https://github.com/LuaJIT/LuaJIT/archive/refs/tags/v$VERSION.tar.gz"
            TAR_NAME="LuaJIT-$VERSION.tar.gz"
        fi
        ;;
    *)
        echo "Unknown runtime: $NAME"
        exit 1
        ;;
esac

TARBALL="$SRC_DIR/$NAME-$SOURCE_VERSION.tar.gz"
if [[ ! -f "$TARBALL" ]]; then
    echo "Fetching $NAME $SOURCE_VERSION..."
    curl -L "$URL" -o "$TARBALL"
fi

EXTRACT_DIR="$SRC_DIR/$NAME-$SOURCE_VERSION"
if [[ ! -d "$EXTRACT_DIR" ]]; then
    mkdir -p "$EXTRACT_DIR"
    tar -xzf "$TARBALL" -C "$EXTRACT_DIR" --strip-components=1
fi

# 2. Build Logic
echo "Building $NAME $VERSION from source $SOURCE_VERSION for $TARGET..."
BUILD_DIR="$OUT_DIR/build"
rm -rf "$BUILD_DIR"
cp -r "$EXTRACT_DIR" "$BUILD_DIR"

INSTALL_DIR="$OUT_DIR/install"
rm -rf "$INSTALL_DIR"
mkdir -p "$INSTALL_DIR"

validate_runtime_layout() {
    test -x "$INSTALL_DIR/bin/lua"

    if [[ "$NAME" == "luajit" ]]; then
        find "$INSTALL_DIR/include" -name lauxlib.h -print -quit | grep -q .
        find "$INSTALL_DIR/include" -name luajit.h -print -quit | grep -q .
        find "$INSTALL_DIR/lib" -name 'libluajit*.a' -print -quit | grep -q .
    else
        for header in lua.h lauxlib.h lualib.h luaconf.h; do
            test -f "$INSTALL_DIR/include/$header"
        done
        test -f "$INSTALL_DIR/lib/liblua.a"
    fi
}

# Compiled objects must not record this build host's directories either:
# zig cc emits debug info by default (compile and include directories), and
# __FILE__ expands to the build tree. Release runtimes carry no debug info.
REPRO_FLAGS="-g0 -ffile-prefix-map=$BUILD_DIR=/moonstone-runtime-build"

# Detect OS and Flags
OS_FLAGS=""
TARGET_SYS=""
if [[ "$TARGET" == *"linux"* ]]; then
    OS_FLAGS="-DLUA_USE_POSIX -DLUA_USE_DLOPEN"
    TARGET_SYS="Linux"
elif [[ "$TARGET" == *"macos"* ]] || [[ "$TARGET" == *"darwin"* ]]; then
    OS_FLAGS="-DLUA_USE_MACOSX"
    TARGET_SYS="Darwin"
elif [[ "$TARGET" == *"freebsd"* ]]; then
    OS_FLAGS="-DLUA_USE_POSIX -DLUA_USE_DLOPEN"
    TARGET_SYS="FreeBSD"
fi

if [[ "$NAME" == "lua" ]]; then
    cd "$BUILD_DIR/src"
    # -Wl,-S drops debug info the C runtime start files bring in (zig's
    # cached crt objects record the directories they were compiled from).
    LUA_LDFLAGS="-Wl,-S"
    if [[ "$TARGET_SYS" == "Linux" ]]; then
        # Lua C modules resolve the Lua API from the interpreter process.
        # Export those symbols from the statically linked runtime binary.
        LUA_LDFLAGS="$LUA_LDFLAGS -Wl,-E"
    fi
    make -j \
        CC="zig cc -target $TARGET" \
        AR="zig ar rcu" \
        RANLIB="zig ranlib" \
        MYCFLAGS="-fPIC -O2 $OS_FLAGS $REPRO_FLAGS" \
        MYLDFLAGS="$LUA_LDFLAGS" \
        MYLIBS="" \
        all

    mkdir -p "$INSTALL_DIR/bin" "$INSTALL_DIR/include" "$INSTALL_DIR/lib"
    cp lua luac "$INSTALL_DIR/bin/"
    cp liblua.a "$INSTALL_DIR/lib/"
    cp lua.h luaconf.h lualib.h lauxlib.h "$INSTALL_DIR/include/"
    if [[ -f "lua.hpp" ]]; then
        cp lua.hpp "$INSTALL_DIR/include/"
    fi

elif [[ "$NAME" == "luajit" ]]; then
    if [[ "$TARGET" == *"riscv64"* ]]; then
        echo "Error: LuaJIT does not support riscv64"
        exit 1
    fi

    cd "$BUILD_DIR"
    # LuaJIT cross-compilation dance
    LDFLAGS=""
    if [[ "$TARGET_SYS" == "Linux" ]]; then
        LDFLAGS="-lm -ldl"
    elif [[ "$TARGET_SYS" == "Darwin" ]]; then
        LDFLAGS="-lm"
        export MACOSX_DEPLOYMENT_TARGET="11.0"
    fi

    # The host `strip` cannot read foreign binaries; let the zig linker strip
    # instead (-s), which works for every target.
    # PREFIX is compiled into the interpreter: any value other than
    # /usr/local becomes LUA_ROOT, the root of the default package.path and
    # package.cpath. Build with the stock /usr/local root (the same defaults
    # the PUC Lua runtimes carry) and stage the install with DESTDIR, so the
    # artifact never records this build host's directories. Moonstone
    # environments set LUA_PATH/LUA_CPATH themselves.
    RUNTIME_PREFIX=/usr/local
    make -j amalg \
        CC="zig cc -target $TARGET" \
        TARGET_AR="zig ar rcus" \
        TARGET_RANLIB="zig ranlib" \
        HOST_CC="cc" \
        PREFIX="$RUNTIME_PREFIX" \
        BUILDMODE=static \
        TARGET_SYS="$TARGET_SYS" \
        TARGET_LDFLAGS="$LDFLAGS -s" \
        TARGET_STRIP=true \
        XCFLAGS="-DLUAJIT_NO_UNWIND -fno-stack-protector $REPRO_FLAGS"

    STAGE_DIR="$OUT_DIR/stage"
    rm -rf "$STAGE_DIR"
    make install PREFIX="$RUNTIME_PREFIX" DESTDIR="$STAGE_DIR" BUILDMODE=static -j1
    cp -R "$STAGE_DIR$RUNTIME_PREFIX/." "$INSTALL_DIR/"
    rm -rf "$STAGE_DIR"
    # Make the pkg-config file relocatable: resolve prefix from its own location.
    for pc_file in "$INSTALL_DIR"/lib/pkgconfig/luajit*.pc; do
        [[ -f "$pc_file" ]] || continue
        sed -i.orig -e 's|^prefix=.*|prefix=${pcfiledir}/../..|' "$pc_file"
        rm -f "$pc_file.orig"
    done
    LUAJIT_BIN=$(find "$INSTALL_DIR/bin" -maxdepth 1 -type f -name 'luajit*' -print -quit)
    test -n "$LUAJIT_BIN"
    ln -sf "$(basename "$LUAJIT_BIN")" "$INSTALL_DIR/bin/lua"
fi

# A runtime artifact is installed into every user's store: it must not carry
# paths of the machine that built it (default package paths, pkg-config
# prefixes, macOS AppleDouble files).
validate_no_host_paths() {
    local leaked=0
    local host_paths=("$OUT_DIR" "$SCRIPT_DIR")
    if [[ -n "${HOME:-}" && "$HOME" != "/" ]]; then
        host_paths+=("$HOME")
    fi
    for host_path in "${host_paths[@]}"; do
        if grep -rlaF -- "$host_path" "$INSTALL_DIR" >"$OUT_DIR/host-path-leaks.txt" 2>/dev/null; then
            echo "Error: runtime artifact records build host path $host_path in:" >&2
            cat "$OUT_DIR/host-path-leaks.txt" >&2
            leaked=1
        fi
    done
    if find "$INSTALL_DIR" -name '._*' -print -quit | grep -q .; then
        echo "Error: runtime artifact contains macOS AppleDouble (._*) files" >&2
        leaked=1
    fi
    rm -f "$OUT_DIR/host-path-leaks.txt"
    return "$leaked"
}

validate_runtime_layout
validate_no_host_paths

# 3. Package and Hash
cd "$INSTALL_DIR"
echo "Computing content hash..."
HASH_FILE="$OUT_DIR/hash.txt"
PYTHON="$SCRIPT_DIR/.venv/bin/python3"

if [[ ! -x "$PYTHON" ]]; then
    "$SCRIPT_DIR/setup-env.sh"
fi

"$PYTHON" - <<EOF
import os
import blake3
from pathlib import Path

hasher = blake3.blake3()
files_dir = Path(".")
for root, dirs, files in os.walk(files_dir):
    dirs.sort()
    for file in sorted(files):
        file_path = Path(root) / file
        rel_path = file_path.relative_to(files_dir)
        # Skip the hash file itself if it's somehow in there (shouldn't be)
        if str(rel_path) == "hash.txt": continue

        hasher.update(str(rel_path).encode())
        with open(file_path, "rb") as f:
            while chunk := f.read(8192):
                hasher.update(chunk)

with open("$HASH_FILE", "w") as f:
    f.write(f"b3:{hasher.hexdigest()}")
EOF

CONTENT_HASH=$(cat "$HASH_FILE")
echo "Hash: $CONTENT_HASH"

# Package into tar.zst
ARTIFACT_NAME="$NAME-$VERSION-$TARGET.tar.zst"
ARTIFACT_PATH="$ARTIFACTS_DIR/$ARTIFACT_NAME"
# COPYFILE_DISABLE keeps macOS tar from adding AppleDouble (._*) entries.
COPYFILE_DISABLE=1 tar -cf - . | zstd -c > "$ARTIFACT_PATH"

echo "Artifact created: $ARTIFACT_PATH"
echo "$CONTENT_HASH" > "$ARTIFACTS_DIR/$ARTIFACT_NAME.hash"

# Compute BLOB hash (hash of the tar.zst itself)
echo "Computing blob hash..."
BLOB_HASH=$("$PYTHON" -c "import blake3; print('b3:' + blake3.blake3(open('$ARTIFACT_PATH', 'rb').read()).hexdigest())")
echo "$BLOB_HASH" > "$ARTIFACTS_DIR/$ARTIFACT_NAME.blob.hash"
echo "Blob Hash: $BLOB_HASH"
