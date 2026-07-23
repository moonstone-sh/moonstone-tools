# Moonstone Tools

Centralized development, testing, and release utilities for the Moonstone ecosystem (Moonstone CLI + Ballad).

This directory consolidates scripts that were previously scattered across `runtime-tools/`, `moonstone.sh/scripts/`, `ballad/release-tools/`, and `moonstone/release-tools/`.

---

## Structure

```
moonstone-tools/
├── src/                          # Lua-based tooling (original)
│   ├── main.lua                  # Entry point
│   ├── registry_builder.lua      # Build Moonstone registry from artifacts
│   ├── generate_sandbox.lua     # Generate synthetic test sandbox
│   ├── generate_mock_rocks.lua  # Generate mock LuaRocks fixtures
│   ├── generate_dummy_registry.lua
│   ├── fetch_registry_artifacts.lua
│   └── lib/
│       └── utils.lua            # Shared utilities (hashing, tar, etc.)
│
├── scripts/
│   ├── runtime/                 # Download, compile, and publish Lua runtimes
│   │   ├── fetch-compile.sh     # Download source and cross-compile with zig cc
│   │   ├── complete-flow.sh     # Orchestrate fetch → compile → publish for all targets
│   │   ├── publish-to-moonstone-sh.sh  # Publish runtime artifacts to moonstone.sh
│   │   └── setup-env.sh         # Set up Python venv for runtime tools
│   │
│   ├── registry/                # Python-based registry generation
│   │   ├── registry-builder.py  # Build complete registry from upstream artifacts
│   │   ├── fetch_registry_artifacts.py  # Download upstream source tarballs
│   │   ├── runtime-pipeline.py  # Async runtime build pipeline (PUC Lua, LuaJIT)
│   │   ├── generate-sandbox.py  # Generate synthetic playground sandbox
│   │   ├── generate-synthetic-playground.py
│   │   └── setup-venv.sh      # Set up Python venv for registry scripts
│   │
│   └── release/                 # Package publishing for Ballad and Moonstone CLI
│       ├── build-ballad-artifact.py     # Build Ballad registry artifact
│       ├── package-release.py         # Package Moonstone CLI release
│       ├── publish-release.sh         # Publish Moonstone CLI to VPS
│       ├── check-newer-version.py     # Version comparison for publishing
│       ├── setup-venv.sh              # Set up Python venv for release scripts
│       └── requirements.txt
│
├── fixtures/
│   └── sandbox/                 # Synthetic test fixtures and local registry
│       ├── registry/              # File-based registry for testing
│       │   ├── registry.toml
│       │   ├── index.toml
│       │   ├── packages/
│       │   └── blobs/
│       └── my-app/              # Sample consumer application
│       └── my-lib/              # Sample library package
│
├── moonstone.toml               # Project manifest with all tool scripts declared
└── README.md                    # This file
```

---

## Usage

All tools are registered as scripts in `moonstone.toml` and can be invoked via `moon run`:

```bash
# Lua-based tools
moon run generate-sandbox
moon run registry-builder
moon run generate-mock-rocks
moon run fetch-registry-artifacts

# Runtime compilation
moon run runtime-fetch-compile lua 5.4.7 x86_64-linux-musl
moon run runtime-complete-flow [token]
moon run runtime-publish [name version]

# Registry generation (Python)
moon run py-registry-builder --output-dir sandbox
moon run py-fetch-artifacts --cache-dir ./cache

# Release tooling
BALLAD_ROOT=../ballad moon run build-ballad-artifact --version 0.1.16
MOONSTONE_ROOT=../moonstone moon run publish-moonstone-cli
```

You can also invoke scripts directly:
```bash
cd ~/Workbench/user/moonstone-tools

# Runtime compilation
bash scripts/runtime/complete-flow.sh [MOONSTONE_PUBLISH_TOKEN]

# Registry builder
python3 scripts/registry/registry-builder.py --output-dir sandbox

# Ballad artifact
BALLAD_ROOT=../ballad python3 scripts/release/build-ballad-artifact.py --version 0.1.16
```

---

## Runtime Compilation (`scripts/runtime/`)

These scripts download Lua/LuaJIT source tarballs, cross-compile them using `zig cc` for multiple targets, and optionally publish them to moonstone.sh.

### Supported targets
- `aarch64-macos`
- `x86_64-linux-gnu`
- `x86_64-linux-musl`
- `aarch64-linux-gnu`
- `aarch64-linux-musl`
- `x86_64-macos`
- `x86_64-freebsd`
- `aarch64-freebsd`
- `riscv64-linux-gnu` (Lua only; LuaJIT unsupported)

### Supported runtimes
- Lua 5.1.5, 5.4.7, 5.5.0
- LuaJIT 2.1.0

### Workflow
1. `fetch-compile.sh <name> <version> <target>` — downloads source and compiles
2. `complete-flow.sh [token]` — loops over all runtimes and targets, then publishes
3. `publish-to-moonstone-sh.sh [<name> <version> [token]]` — generates descriptor and uploads one runtime, or all discovered artifacts when name/version are omitted

Artifacts are produced in `runtime-tools/artifacts/` (original location) or `out/` (relative to script dir).

---

## Registry Generation (`scripts/registry/`)

These Python scripts build a complete Moonstone registry from upstream artifacts.

### `registry-builder.py`
Builds a faithful registry with deterministic tarballs, real Blake3 hashes, and complete descriptors.

```bash
python3 scripts/registry/registry-builder.py --output-dir sandbox --cache-dir .cache
```

### `fetch_registry_artifacts.py`
Downloads upstream source tarballs (Lua, LuaJIT, inspect, luassert) to a local cache.

### `runtime-pipeline.py`
Async build pipeline with strategies for PUC Lua and LuaJIT. Uses `zig cc` for cross-compilation.

---

## Release Tools (`scripts/release/`)

### Ballad Artifact Builder
`build-ballad-artifact.py` packages Ballad into a Moonstone registry artifact:
```bash
BALLAD_ROOT=../ballad python3 scripts/release/build-ballad-artifact.py --version 0.1.16
```

### Moonstone CLI Publisher
`publish-release.sh` builds and publishes Moonstone CLI releases:
```bash
MOONSTONE_ROOT=../moonstone bash scripts/release/publish-release.sh
```

Requires:
- `MOONSTONE_RELEASE_HOST` (default: `vps`)
- `MOONSTONE_RELEASES_PATH` (default: `/home/moonstone/moonstone.sh/public/releases`)
- SSH access to the release host

---

## Environment Setup

Some Python scripts require a virtual environment with `blake3`, `requests`, `zstandard`:

```bash
# Runtime tools
bash scripts/runtime/setup-env.sh

# Registry scripts
bash scripts/registry/setup-venv.sh

# Release scripts
bash scripts/release/setup-venv.sh
```

---

## Historical Note

These utilities were previously scattered across:
- `runtime-tools/` — runtime compilation bash scripts
- `moonstone.sh/scripts/` — Python registry builders and fetchers
- `ballad/release-tools/` — Ballad artifact builder
- `moonstone/release-tools/` — Moonstone CLI release publisher

They have been centralized here so the ecosystem can be iterated on without touching production infrastructure.
