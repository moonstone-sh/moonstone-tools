#!/usr/bin/env python3
"""Generate the sandbox directory for Moonstone battle testing.

Usage:
    python3 scripts/generate-sandbox.py
    python3 scripts/generate-sandbox.py --clean
"""

import argparse
import os
import shutil
import sys

PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PLAYGROUND = os.path.join(PROJECT_ROOT, "sandbox")


def write(path: str, content: str) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(content)
    print(f"  written: {os.path.relpath(path, PROJECT_ROOT)}")


def generate() -> None:
    if os.path.exists(PLAYGROUND):
        print(f"Removing existing {PLAYGROUND}")
        shutil.rmtree(PLAYGROUND)

    print(f"Generating sandbox...")

    # ──────────────
    # my-lib: a library package
    # ──────────────
    write(
        os.path.join(PLAYGROUND, "my-lib/moonstone.toml"),
        '[package]\nname = "my-lib"\nversion = "0.1.0"\nkind = "lib"\n\n[runtime]\nlua = "^5.4"\n\n[dependencies.libs]\n',
    )
    write(
        os.path.join(PLAYGROUND, "my-lib/build.zig.zon"),
        '.{\n    .name = .my_lib,\n    .version = "0.1.0",\n    .paths = .{\n        "build.zig.zon",\n        "moonstone.toml",\n        "src",\n    },\n}\n',
    )
    write(
        os.path.join(PLAYGROUND, "my-lib/.gitignore"),
        ".moonstone/\nmoonstone.lock\n",
    )
    write(
        os.path.join(PLAYGROUND, "my-lib/src/my_lib/init.lua"),
        'local my_lib = {}\n\nfunction my_lib.greet(name)\n    return "Hello, " .. (name or "world") .. "!"\nend\n\nreturn my_lib\n',
    )

    # ──────────────
    # my-app: a consumer app
    # ──────────────
    write(
        os.path.join(PLAYGROUND, "my-app/moonstone.toml"),
        '[package]\nname = "my-app"\nversion = "0.1.0"\nkind = "script"\n\n[runtime]\nlua = "^5.4"\n\n[dependencies.libs]\n',
    )
    write(
        os.path.join(PLAYGROUND, "my-app/build.zig.zon"),
        '.{\n    .name = .my_app,\n    .version = "0.1.0",\n    .paths = .{\n        "build.zig.zon",\n        "moonstone.toml",\n        "src",\n    },\n}\n',
    )
    write(
        os.path.join(PLAYGROUND, "my-app/.gitignore"),
        ".moonstone/\nmoonstone.lock\n",
    )
    write(
        os.path.join(PLAYGROUND, "my-app/src/main.lua"),
        '#!/usr/bin/env lua\nlocal my_lib = require("my_lib")\nprint(my_lib.greet("synthetic"))\n',
    )

    # ──────────────
    # SYNTHETIC_INSTALL.sh
    # ──────────────
    synthetic_install_path = os.path.join(PLAYGROUND, "SYNTHETIC_INSTALL.sh")
    write(
        synthetic_install_path,
        '''#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
MOON_BIN="${PROJECT_ROOT}/zig-out/bin/moon"

# ──────────────
# 1. Validate moon binary exists
# ──────────────
if [[ ! -x "${MOON_BIN}" ]]; then
    echo "ERROR: moon binary not found at ${MOON_BIN}"
    echo "Run: zig build"
    exit 1
fi

# ──────────────
# 2. Set up disposable environment
# ──────────────
export MOONSTONE_HOME="/tmp/moonstone-synthetic-home"
export MOONSTONE_CONFIG="${MOONSTONE_HOME}/config"
export MOONSTONE_DATA="${MOONSTONE_HOME}/data"
export MOONSTONE_CACHE="${MOONSTONE_HOME}/cache"
export MOONSTONE_REGISTRY_PATH="${SCRIPT_DIR}/registry"
export XDG_CONFIG_HOME="${MOONSTONE_HOME}/xdg-config"
export XDG_DATA_HOME="${MOONSTONE_HOME}/xdg-data"
export XDG_CACHE_HOME="${MOONSTONE_HOME}/xdg-cache"
export PATH="${MOON_BIN%/*}:${PATH}"

rm -rf "${MOONSTONE_HOME}"
mkdir -p "${MOONSTONE_CONFIG}/links"
mkdir -p "${MOONSTONE_DATA}/store/v0"
mkdir -p "${MOONSTONE_DATA}/index/v0"
mkdir -p "${MOONSTONE_DATA}/tmp"
mkdir -p "${MOONSTONE_CACHE}/downloads"
mkdir -p "${MOONSTONE_DATA}/v0/shims"
mkdir -p "${XDG_CONFIG_HOME}"
mkdir -p "${XDG_DATA_HOME}"
mkdir -p "${XDG_CACHE_HOME}"

# ──────────────
# 3. Write minimal config.toml
# ──────────────
cat > "${MOONSTONE_CONFIG}/config.toml" << EOF
store = "${MOONSTONE_DATA}/store/v0"
index = "${MOONSTONE_DATA}/index/v0"
cache = "${MOONSTONE_CACHE}"
downloads = "${MOONSTONE_CACHE}/downloads"
shims = "${MOONSTONE_DATA}/v0/shims"

[registries.synthetic]
path = "${SCRIPT_DIR}/registry"
priority = 100
EOF

# ──────────────
# 4. Print banner
# ──────────────
cat << 'BANNER'
╔══════════════════════════════════════════════════════════════════╗
║                 MOONSTONE SYNTHETIC PLAYGROUND                     ║
╠══════════════════════════════════════════════════════════════════╣
║  Environment is isolated under /tmp/moonstone-synthetic-home       ║
║  Never touches ~/.moonstone, global registries, or real store.   ║
╚══════════════════════════════════════════════════════════════════╝
BANNER

echo ""
echo "  moon binary:  ${MOON_BIN}"
echo "  MOONSTONE_HOME: ${MOONSTONE_HOME}"
echo "  PATH updated:   ${MOON_BIN%/*}"
echo ""
echo "  Available test projects:"
echo "    ${SCRIPT_DIR}/my-lib    (library package)"
echo "    ${SCRIPT_DIR}/my-app    (consumer app)"
echo ""
echo "  Registry (local):"
echo "    ${SCRIPT_DIR}/registry/"
echo ""
echo "  Quick start:"
echo "    cd ${SCRIPT_DIR}/my-lib && moon link"
echo "    cd ${SCRIPT_DIR}/my-app && moon add link:my-lib"
echo "    cd ${SCRIPT_DIR}/my-app && moon sync"
echo ""
echo "  Run integration tests:"
echo "    cd ${SCRIPT_DIR} && ./RUN_SYNTHETIC_TESTS.sh"
echo ""

# ──────────────
# 5. Shell integration
# ──────────────
if command -v moon >/dev/null 2>&1; then
    echo "  moon --version: $(moon --version 2>/dev/null || echo 'N/A')"
    echo ""
fi

# Drop into a subshell so the env vars survive
exec bash --rcfile <(
    echo 'export PS1="\[\e[36m\][synthetic]\[\e[0m\] $ "'
    echo "export PATH=\"${PATH}\""
    echo "export MOONSTONE_HOME=\"${MOONSTONE_HOME}\""
    echo "export MOONSTONE_CONFIG=\"${MOONSTONE_CONFIG}\""
    echo "export MOONSTONE_DATA=\"${MOONSTONE_DATA}\""
    echo "export MOONSTONE_CACHE=\"${MOONSTONE_CACHE}\""
    echo "export MOONSTONE_REGISTRY_PATH=\"${MOONSTONE_REGISTRY_PATH}\""
    echo "export PROJECT_ROOT=\"${PROJECT_ROOT}\""
    echo "export SCRIPT_DIR=\"${SCRIPT_DIR}\""
    echo "cd \"${SCRIPT_DIR}\""
) -i
''',
    )
    os.chmod(synthetic_install_path, 0o755)
    print(f"  executable: {os.path.relpath(synthetic_install_path, PROJECT_ROOT)}")

    # ──────────────
    # RUN_SYNTHETIC_TESTS.sh
    # ──────────────
    test_runner_path = os.path.join(PLAYGROUND, "RUN_SYNTHETIC_TESTS.sh")
    write(
        test_runner_path,
        '''#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
MOON_BIN="${PROJECT_ROOT}/zig-out/bin/moon"

if [[ ! -x "${MOON_BIN}" ]]; then
    echo "ERROR: moon binary not found at ${MOON_BIN}"
    echo "Run: zig build"
    exit 1
fi

export MOONSTONE_HOME="/tmp/moonstone-synthetic-home"
export MOONSTONE_CONFIG="${MOONSTONE_HOME}/config"
export MOONSTONE_DATA="${MOONSTONE_HOME}/data"
export MOONSTONE_CACHE="${MOONSTONE_HOME}/cache"
export MOONSTONE_REGISTRY_PATH="${SCRIPT_DIR}/registry"
export XDG_CONFIG_HOME="${MOONSTONE_HOME}/xdg-config"
export XDG_DATA_HOME="${MOONSTONE_HOME}/xdg-data"
export XDG_CACHE_HOME="${MOONSTONE_HOME}/xdg-cache"
export PATH="${MOON_BIN%/*}:${PATH}"

rm -rf "${MOONSTONE_HOME}"
mkdir -p "${MOONSTONE_CONFIG}/links"
mkdir -p "${MOONSTONE_DATA}/store/v0"
mkdir -p "${MOONSTONE_DATA}/index/v0"
mkdir -p "${MOONSTONE_DATA}/tmp"
mkdir -p "${MOONSTONE_CACHE}/downloads"
mkdir -p "${MOONSTONE_DATA}/v0/shims"
mkdir -p "${XDG_CONFIG_HOME}"
mkdir -p "${XDG_DATA_HOME}"
mkdir -p "${XDG_CACHE_HOME}"

cat > "${MOONSTONE_CONFIG}/config.toml" << EOF
store = "${MOONSTONE_DATA}/store/v0"
index = "${MOONSTONE_DATA}/index/v0"
cache = "${MOONSTONE_CACHE}"
downloads = "${MOONSTONE_CACHE}/downloads"
shims = "${MOONSTONE_DATA}/v0/shims"

[registries.synthetic]
path = "${SCRIPT_DIR}/registry"
priority = 100
EOF

PASS=0
FAIL=0

run_cmd() {
    local label="$1"
    shift
    echo ""
    echo "━━━ ${label} ━━━"
    if "$@"; then
        echo "  ✓ ${label}"
        ((PASS+=1))
    else
        echo "  ✗ ${label}"
        ((FAIL+=1))
    fi
}

# ═══════════════════════════════════════════════════════════════════
# Flow 1: Local live link
# ═══════════════════════════════════════════════════════════════════
echo ""
echo "═══════════════════════════════════════════════════════════════════"
echo "  Flow 1: Local live link"
echo "═══════════════════════════════════════════════════════════════════"

run_cmd "register my-lib" \
    bash -c 'cd "'"${SCRIPT_DIR}"'/my-lib" && moon link'

run_cmd "consume my-lib in my-app" \
    bash -c 'cd "'"${SCRIPT_DIR}"'/my-app" && moon add link:my-lib --no-sync'

run_cmd "sync my-app with live link" \
    bash -c 'cd "'"${SCRIPT_DIR}"'/my-app" && moon sync'

run_cmd "check env has live symlink" \
    bash -c 'cd "'"${SCRIPT_DIR}"'/my-app" && test -L .moonstone/env/share/lua/5.4/my_lib/init.lua || test -d .moonstone/env/share/lua/5.4/my_lib'

# ═══════════════════════════════════════════════════════════════════
# Flow 2: Registry install (requires working resolver + materializer)
# ═══════════════════════════════════════════════════════════════════
echo ""
echo "═══════════════════════════════════════════════════════════════════"
echo "  Flow 2: Registry install"
echo "═══════════════════════════════════════════════════════════════════"

# Reset my-app
rm -rf "${SCRIPT_DIR}/my-app/.moonstone"
cat > "${SCRIPT_DIR}/my-app/moonstone.toml" << 'EOF'
[package]
name = "my-app"
version = "0.1.0"
kind = "script"

[runtime]
lua = "^5.4"

[dependencies.libs]
EOF

run_cmd "use lua 5.4" \
    bash -c 'cd "'"${SCRIPT_DIR}"'/my-app" && moon interpreter set lua@5.4 --no-sync'

run_cmd "add inspect" \
    bash -c 'cd "'"${SCRIPT_DIR}"'/my-app" && moon add inspect --no-sync'

run_cmd "sync from registry" \
    bash -c 'cd "'"${SCRIPT_DIR}"'/my-app" && moon sync'

# ═══════════════════════════════════════════════════════════════════
# Flow 3: Direct local path dependency
# ═══════════════════════════════════════════════════════════════════
echo ""
echo "═══════════════════════════════════════════════════════════════════"
echo "  Flow 3: Direct local path dependency"
echo "═══════════════════════════════════════════════════════════════════"

# Reset my-app again
rm -rf "${SCRIPT_DIR}/my-app/.moonstone"
cat > "${SCRIPT_DIR}/my-app/moonstone.toml" << 'EOF'
[package]
name = "my-app"
version = "0.1.0"
kind = "script"

[runtime]
lua = "^5.4"

[dependencies.libs]
EOF

run_cmd "add path:../my-lib" \
    bash -c 'cd "'"${SCRIPT_DIR}"'/my-app" && moon add path:../my-lib --no-sync'

run_cmd "sync with path dependency" \
    bash -c 'cd "'"${SCRIPT_DIR}"'/my-app" && moon sync'

# ═══════════════════════════════════════════════════════════════════
# Summary
# ═══════════════════════════════════════════════════════════════════
echo ""
echo "═══════════════════════════════════════════════════════════════════"
echo "  Results: ${PASS} passed, ${FAIL} failed"
echo "═══════════════════════════════════════════════════════════════════"

if (( FAIL > 0 )); then
    exit 1
fi
''',
    )
    os.chmod(test_runner_path, 0o755)
    print(f"  executable: {os.path.relpath(test_runner_path, PROJECT_ROOT)}")

    print(f"\nDone. Generated project stubs. Next steps:")
    print(f"  1. zig build")
    print(f"  2. python3 scripts/registry-builder.py")
    print(f"  3. cd sandbox && ./SYNTHETIC_INSTALL.sh")
    print(f"  4. cd sandbox && ./RUN_SYNTHETIC_TESTS.sh")

def main() -> int:
    parser = argparse.ArgumentParser(description="Generate sandbox for Moonstone battle testing")
    parser.add_argument("--clean", action="store_true", help="Remove existing sandbox before generating")
    args = parser.parse_args()

    if args.clean and os.path.exists(PLAYGROUND):
        print(f"Removing {PLAYGROUND}")
        shutil.rmtree(PLAYGROUND)

    generate()
    return 0


if __name__ == "__main__":
    sys.exit(main())
