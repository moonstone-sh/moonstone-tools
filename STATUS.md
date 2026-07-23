# Dependency Role Implementation — Status

**Date:** 2026-06-05
**Context:** Implementing dependency roles and capabilities across Moonstone (Zig) and Ballad (Lua)

---

## Build Verification

- `zig build` — **PASSED** (native target compiles cleanly after fixing `groups` -> `roles` in `run_env.zig` and `from_string` -> `fromString` API mismatch)

---

## Phase 1–3 Complete (from previous sessions)

- `DependencyRole` enum: `dev`, `tool`, `runtime`, `helper`, `external`, `optional`
- Flat-array dependency parsing in `manifest.zig`
- Authoring aliases: `[dependencies.vendor-exec]` → `helper`, `[dependencies.runtime-exec]` → `helper`
- Resolution, sync, materialization, and remove logic updated to use flat array

---

## Phase 4 — Environment Scope Projection (Moonstone Zig)

**`src/core/project/linker.zig`**

- `ArtifactRoles` type, `primaryRoleForArtifact()`, scoped `tools/` and `helpers/` directories
- Tool/helper binaries linked into scoped subdirectories with wrapper symlinks in main `bin/`
- `peers.toml` and `optional.toml` metadata generation

**`src/cli/commands/sync.zig`**

- Builds `artifact_roles` map from `package_groups` before calling linker

---

## Phase 5 — Ballad Consumes Moonstone Roles

**`src/ballad/plugins/moonstone.lua`**

- `project` node extracts flat `dependencies` and exposes `metadata.dependencies` grouped by role

**`src/ballad/plugins/registry.lua`**

- Emits `external` and `optional` as `[[dependencies]]` sections in `package.toml`

---

## Phase 6 — Nvim Dependency Classification

**`src/ballad/plugins/nvim.lua`**

- Added `helper_deps` and `role == "helper"` classification
- Layout metadata includes `helper = helper_deps`

**`src/ballad/deps.lua`**

- `deps.classify()` supports any role string via `spec.role or "runtime"`

---

## Phase 7 — Multi-Capability Package Model

**`src/core/domain/manifest.zig`**

- Added `script`, `asset`, `ballad_plugin` fields to `Provides` struct
- Added `module: ?[]const u8` field to `FeatureProvision` for `ballad_plugin`
- Updated `clone`, `deinit`, provision parsing, and `serializeProvides` to handle new kinds
- Parsing now recognizes: `"script"`, `"asset"`, `"ballad_plugin"`
- Serialization includes `module` field when present

**`src/core/store/driver.zig`**

- Added SQLite tables: `provides_script`, `provides_asset`, `provides_ballad_plugin`
- Updated `insert_manifest` to write new provision kinds
- Updated `get_provisions` to read new provision kinds (return struct now includes `scripts`, `assets`, `ballad_plugins`)
- Updated `delete_artifact` to delete from new tables

**`src/core/project/linker.zig`**

- Updated deinit to free new provision arrays
- Added processing: scripts → `bin_map`, assets → `lua_map`, ballad_plugins → `lua_map`

---

## Phase 8 — Multi-Role Dependency Support

**Goal:** Allow the same package to appear multiple times with different roles.

**Partially implemented.** The infrastructure supports multi-role:

- `MoonstoneToml.dependencies` flat array allows duplicate entries with different `role`
- `sync.zig` builds `package_groups` which collects ALL roles per package name (no deduplication of roles)
- `artifact_roles` map stores all groups for each artifact hash
- Lockfile `groups` field preserves role information per package

**Limitation:** The linker uses `primaryRoleForArtifact()` which returns a single dominant role.

---

## Phase 9 — Registry Loading Fix + Role-Aware `moon add`

### `moon add` now supports dependency roles

**`src/cli/commands/add.zig`**

- Added `--role <role>` canonical flag
- Added convenience aliases: `--tool`, `--helper`, `--external`, `--optional`
- Kept `--dev` for backward compatibility
- Updated `printHelp` with new flags and examples

**`src/core/domain/manifest.zig`**

- Changed `add_dependency` signature from `dev: bool, kind: Kind` to `role: DependencyRole, optional: bool`
- Dependency entries now correctly record both `role` and `optional`
- Added `extractRegistriesFromToml` helper supporting both `[[registries]]` array syntax and `[registries.name]` dotted-table syntax

### Registry resolver fix

**`src/core/registry/registry_resolver.zig`**

- Rewritten to parse `moonstone.toml` as `toml.Parser(toml.Table)` instead of `toml.Parser(MoonstoneToml)`
- Uses shared `extractRegistriesFromToml` helper to support both array and table syntax
- Added gated debug traces via `MOONSTONE_TRACE_REGISTRY=1`
- Parse failures are now traced (not silently swallowed)
- Fallback to default registry is explicitly traced

**`src/core/project/run_env.zig`**

- Fixed `LockEntry` field access: `groups` → `roles`

### Test environment scripts

**`moonstone-tools/scripts/setup-test-env.sh`**

- Changed `config.toml` to use `[[registries]]` array syntax
- Fixed ballad blob URL path depth (`../../../` → `../../../../`)

**`moonstone-tools/scripts/verify-test-env.sh`**

- Changed project `moonstone.toml` append to use `[[registries]]` array syntax

**`moonstone-tools/moonstone.toml`**

- Changed to use `[[registries]]` array syntax

### Docs

- `docs/DEPENDENCY-ROLES.md` — New. Full role taxonomy, `moon add` API, scope projection rules, authoring aliases.
- `docs/GLOSSARY.md` — New. Disambiguates `Kind` vs `DependencyRole`, defines all roles and multi-role/multi-capability concepts.
- `docs/ADD-PACKAGE.md` — Updated verification section with role-based `add` commands.

### Test results

```
=== Resolution Check ===
  ✓ moon init succeeded
  ✓ moon interpreter set testing/lua@5.4.7 succeeded
  ✓ moon add testing/lua@5.4.7 succeeded
  ✓ moon add testing/ballad succeeded
  ✓ moon sync succeeded
  ✓ .moonstone/env/ directory exists
  ✓ moon list shows testing/lua
  ✓ moon list shows testing/ballad
  ✓ moon env works inside project

Passed: 12 / 13
```

---

## Remaining Work / Next Steps

1. **Multi-role linker** — Update linker to iterate over all roles per artifact instead of using `primaryRoleForArtifact()`
2. **Ballad discovery** — Verify Ballad can discover `ballad_plugin` providers from `provides.ballad_plugin` in the store
3. **Integration tests** — Test `moon sync` with packages declaring new provision kinds
4. **Regression tests** — Add tests for registry parsing (array syntax, parse failure visibility, no accidental online query)
