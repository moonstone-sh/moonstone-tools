# Moonstone Tools

Development utilities for the Moonstone ecosystem. This repository intentionally
contains only the supported local tooling surface:

- deterministic Lua registry and sandbox fixtures;
- runtime and LÖVE artifact construction; and
- isolated test-environment helpers.

Release publication belongs to each repository's GitHub Actions workflow. Ballad
creates package artifacts from its `partiture.lua`; Moonstone publishes immutable
CLI assets from its tagged release workflow.

## Supported Commands

Run these through the Moonstone project environment:

```bash
moon run generate-sandbox
moon run registry-builder
moon run generate-mock-rocks <directory> <port>
moon run generate-dummy-registry
moon run fetch-registry-artifacts --cache-dir .cache
moon run verify-test-env
```

The Lua generators under `src/` are the canonical fixture implementation. They
produce the registry, sandbox, and mock LuaRocks inputs used by Moonstone's test
suite; do not replace them with an independent Python pipeline.

## Runtime Artifacts

Runtime tooling builds Lua and LuaJIT with `zig cc`, validates native module
linkage, refuses an artifact that records a build-host path (default
`package.path`, debug info, pkg-config prefix) or macOS `._*` files, and publishes runtime package descriptors through the current registry
API when explicitly supplied a token.

```bash
# Build one runtime target.
moon run runtime-fetch-compile lua 5.4.7 x86_64-linux-musl

# Build the supported runtime matrix.
moon run runtime-complete-flow

# Publish explicitly with a write:registry token.
MOONSTONE_PUBLISH_TOKEN=... moon run runtime-publish lua 5.4.7
```

LÖVE has dedicated preparation and packaging helpers:

```bash
moon run runtime-prepare-love-roots
moon run runtime-package-love --help
moon run runtime-package-love-matrix
```

Runtime build output under `scripts/runtime/out/`, `artifacts/`, `src/`, and
`work/` is generated, local, and disposable. It is intentionally ignored by Git.

## Test Environment

`scripts/setup-test-env.sh` is sourced by shell scenarios to set an isolated
Moonstone home, cache, registry, and XDG environment. It is not a `moon run`
command because it must modify the caller's shell. Check an active setup with:

```bash
moon run verify-test-env
```

## Deliberately Absent

The former Python registry builders, synthetic-playground generators, and
VPS-based release publisher were retired. They duplicated the Lua fixture tools,
Ballad's artifact graph, or the GitHub Release workflow and created conflicting
authoritative paths.
