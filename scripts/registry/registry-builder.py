#!/usr/bin/env python3
"""Build a faithful Moonstone registry from fetched upstream artifacts.

Downloads real artifacts, repackages them into deterministic tarballs with real
Blake3 hashes, and generates a complete registry topology.

Usage:
    python3 scripts/registry-builder.py --output-dir sandbox
    python3 scripts/registry-builder.py --verify sandbox/registry
"""

import argparse
import gzip
import hashlib
import io
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile

try:
    import zstandard
    HAS_ZSTD = True
except ImportError:
    HAS_ZSTD = False

# Import fetcher module
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fetch_registry_artifacts as fetcher


# ── Blake3 ───────────────────────────────────────────────────────────────────
try:
    import blake3
    HAS_BLAKE3 = True
except ImportError:
    HAS_BLAKE3 = False


def blake3_hash(data: bytes) -> str:
    """Compute Blake3 hash of bytes, returning 'b3:hex'."""
    if HAS_BLAKE3:
        return f"b3:{blake3.blake3(data).hexdigest()}"

    result = subprocess.run(
        ["b3sum", "--no-names", "-"],
        input=data,
        capture_output=True,
        text=True,
    )
    if result.returncode == 0:
        return f"b3:{result.stdout.strip()}"

    raise RuntimeError(
        "blake3 not available. Install via one of:\n"
        "  ./scripts/setup-venv.sh\n"
        "  pip install blake3\n"
        "  brew/apt install b3sum"
    )


def blake3_hash_file(path: str) -> str:
    with open(path, "rb") as f:
        return blake3_hash(f.read())


# ── Deterministic Tar ──────────────────────────────────────────────────────
def create_deterministic_tar_gz(
    files: dict[str, bytes], output_path: str
) -> None:
    """Create a reproducible tar.gz archive.

    Normalizes:
    - Sorted lexicographic path order
    - mtime = 0
    - uid/gid = 0
    - uname/gname = ""
    - directories = 0755
    - regular files = 0644 (bin/* = 0755)
    - gzip mtime = 0
    """
    # Collect all paths including inferred directories
    all_paths: set[str] = set(files.keys())
    for path in files:
        parts = path.split("/")
        for i in range(1, len(parts)):
            all_paths.add("/".join(parts[:i]) + "/")

    # Sort: directories first, then files, both lexicographically
    sorted_paths = sorted(all_paths, key=lambda p: (not p.endswith("/"), p))

    tar_buf = io.BytesIO()
    with tarfile.open(fileobj=tar_buf, mode="w") as tar:
        for path in sorted_paths:
            if path.endswith("/"):
                info = tarfile.TarInfo(name=path)
                info.type = tarfile.DIRTYPE
                info.mode = 0o755
                info.uid = 0
                info.gid = 0
                info.uname = ""
                info.gname = ""
                info.mtime = 0
                tar.addfile(info)
            else:
                data = files[path]
                info = tarfile.TarInfo(name=path)
                info.type = tarfile.REGTYPE
                info.mode = 0o755 if path.startswith("bin/") else 0o644
                info.uid = 0
                info.gid = 0
                info.uname = ""
                info.gname = ""
                info.mtime = 0
                info.size = len(data)
                tar.addfile(info, io.BytesIO(data))

    tar_buf.seek(0)
    with open(output_path, "wb") as f:
        with gzip.GzipFile(fileobj=f, mode="wb", mtime=0) as gz:
            gz.write(tar_buf.getvalue())


# ── Artifact Builders ──────────────────────────────────────────────────────
def build_lua_artifact(raw_tarball: str, version: str, output_dir: str) -> dict:
    """Build a Lua runtime artifact from upstream source tarball."""
    files: dict[str, bytes] = {}

    # bin/lua wrapper
    files["bin/lua"] = (
        f"#!/usr/bin/env bash\n"
        f"# Lua {version} synthetic runtime stub\n"
        f'exec /usr/bin/env lua "$@"\n'
    ).encode("utf-8")

    # bin/luac wrapper
    files["bin/luac"] = (
        f"#!/usr/bin/env bash\n"
        f"# Lua {version} compiler stub\n"
        f'echo "luac {version} (synthetic stub)"\n'
    ).encode("utf-8")

    # Extract headers from upstream src/
    with tempfile.TemporaryDirectory() as tmpdir:
        with tarfile.open(raw_tarball, "r:gz") as tar:
            tar.extractall(path=tmpdir)

        extracted = [
            d
            for d in os.listdir(tmpdir)
            if d.startswith("lua-") and os.path.isdir(os.path.join(tmpdir, d))
        ]
        if not extracted:
            raise RuntimeError(f"No lua directory found in {raw_tarball}")
        lua_dir = os.path.join(tmpdir, extracted[0])
        src_dir = os.path.join(lua_dir, "src")

        header_names = ["lua.h", "luaconf.h", "lualib.h", "lauxlib.h", "lua.hpp"]
        for h in header_names:
            h_path = os.path.join(src_dir, h)
            if os.path.exists(h_path):
                with open(h_path, "rb") as f:
                    files[f"include/{h}"] = f.read()

    # Empty directory markers
    files["lib/.gitkeep"] = b""
    files["share/lua/5.4/.gitkeep"] = b""

    artifact_name = f"lua-{version}-native-lua54.tar.gz"
    artifact_path = os.path.join(output_dir, artifact_name)
    create_deterministic_tar_gz(files, artifact_path)

    headers_found = [h for h in header_names if f"include/{h}" in files]

    return {
        "name": "lua",
        "version": version,
        "kind": "runtime",
        "description": f"Lua {version} runtime",
        "source_hash": blake3_hash_file(raw_tarball),
        "artifact_hash": blake3_hash_file(artifact_path),
        "artifact_path": artifact_path,
        "artifact_bytes": os.path.getsize(artifact_path),
        "artifact_name": artifact_name,
        "compat_runtimes": [],
        "lua_api": "lua54",
        "lua_abi": "lua54",
        "target": "native",
        "strip_components": 0,
        "provides": {
            "runtime": [{"name": "lua", "version": version, "abi": "lua54"}],
            "bin": [
                {"name": "lua", "path": "bin/lua"},
                {"name": "luac", "path": "bin/luac"},
            ],
            "headers": [{"name": h, "path": f"include/{h}"} for h in headers_found],
            "native_lib": [],
            "lua_module": [],
        },
    }


def build_luajit_artifact(raw_tarball: str, version: str, output_dir: str) -> dict:
    """Build a luajit runtime artifact from upstream source tarball."""
    files: dict[str, bytes] = {}

    with tempfile.TemporaryDirectory() as tmpdir:
        with tarfile.open(raw_tarball, "r:gz") as tar:
            tar.extractall(path=tmpdir)

        extracted = [
            d
            for d in os.listdir(tmpdir)
            if d.lower().startswith("luajit") and os.path.isdir(os.path.join(tmpdir, d))
        ]
        if not extracted:
            raise RuntimeError(f"No luajit directory found in {raw_tarball}")
        luajit_dir = os.path.join(tmpdir, extracted[0])
        src_dir = os.path.join(luajit_dir, "src")

        header_names = ["lua.h", "luaconf.h", "lualib.h", "lauxlib.h", "lua.hpp", "luajit.h"]
        for h in header_names:
            h_path = os.path.join(src_dir, h)
            if os.path.exists(h_path):
                with open(h_path, "rb") as f:
                    files[f"include/{h}"] = f.read()

    # Empty directory markers
    files["lib/.gitkeep"] = b""
    files["share/lua/5.1/.gitkeep"] = b""

    artifact_name = f"luajit-{version}-native-lua51.tar.gz"
    artifact_path = os.path.join(output_dir, artifact_name)
    create_deterministic_tar_gz(files, artifact_path)

    headers_found = [h for h in header_names if f"include/{h}" in files]

    return {
        "name": "luajit",
        "version": version,
        "kind": "runtime",
        "description": f"LuaJIT {version} runtime",
        "source_hash": blake3_hash_file(raw_tarball),
        "artifact_hash": blake3_hash_file(artifact_path),
        "artifact_path": artifact_path,
        "artifact_bytes": os.path.getsize(artifact_path),
        "artifact_name": artifact_name,
        "compat_runtimes": [],
        "lua_api": "lua51",
        "lua_abi": "lua51",
        "target": "native",
        "strip_components": 0,
        "provides": {
            "runtime": [{"name": "luajit", "version": version, "abi": "lua51"}],
            "bin": [
                {"name": "luajit", "path": "bin/luajit"},
            ],
            "headers": [{"name": h, "path": f"include/{h}"} for h in headers_found],
            "native_lib": [],
            "lua_module": [],
        },
    }


def build_inspect_artifact(raw_tarball: str, version: str, output_dir: str) -> dict:
    """Build an inspect library artifact from upstream source tarball."""
    files: dict[str, bytes] = {}

    with tempfile.TemporaryDirectory() as tmpdir:
        with tarfile.open(raw_tarball, "r:gz") as tar:
            tar.extractall(path=tmpdir)

        extracted = [
            d
            for d in os.listdir(tmpdir)
            if d.startswith("inspect") and os.path.isdir(os.path.join(tmpdir, d))
        ]
        if not extracted:
            raise RuntimeError(f"No inspect directory found in {raw_tarball}")
        inspect_dir = os.path.join(tmpdir, extracted[0])

        # Find inspect.lua
        inspect_lua_path = os.path.join(inspect_dir, "inspect.lua")
        if not os.path.exists(inspect_lua_path):
            for root, _, filenames in os.walk(inspect_dir):
                if "inspect.lua" in filenames:
                    inspect_lua_path = os.path.join(root, "inspect.lua")
                    break

        with open(inspect_lua_path, "rb") as f:
            files["lua/inspect.lua"] = f.read()

    artifact_name = f"inspect-{version}-native-lua54.tar.gz"
    artifact_path = os.path.join(output_dir, artifact_name)
    create_deterministic_tar_gz(files, artifact_path)

    return {
        "name": "inspect",
        "version": version,
        "kind": "lib",
        "description": "Human-readable representation of Lua tables",
        "source_hash": blake3_hash_file(raw_tarball),
        "artifact_hash": blake3_hash_file(artifact_path),
        "artifact_path": artifact_path,
        "artifact_bytes": os.path.getsize(artifact_path),
        "artifact_name": artifact_name,
        "compat_runtimes": ["lua54"],
        "lua_abi": "lua54",
        "target": "native",
        "strip_components": 0,
        "provides": {
            "runtime": [],
            "bin": [],
            "headers": [],
            "native_lib": [],
            "lua_module": [{"name": "inspect", "path": "lua/inspect.lua"}],
        },
    }


def build_luassert_artifact(raw_tarball: str, version: str, output_dir: str) -> dict:
    """Build a luassert library artifact from upstream source tarball."""
    files: dict[str, bytes] = {}

    with tempfile.TemporaryDirectory() as tmpdir:
        with tarfile.open(raw_tarball, "r:gz") as tar:
            tar.extractall(path=tmpdir)

        extracted = [
            d
            for d in os.listdir(tmpdir)
            if d.startswith("luassert") and os.path.isdir(os.path.join(tmpdir, d))
        ]
        if not extracted:
            raise RuntimeError(f"No luassert directory found in {raw_tarball}")
        luassert_dir = os.path.join(tmpdir, extracted[0])

        # Copy src/ contents to lua/
        src_dir = os.path.join(luassert_dir, "src")
        if os.path.isdir(src_dir):
            for root, _, filenames in os.walk(src_dir):
                for filename in filenames:
                    full_path = os.path.join(root, filename)
                    rel_path = os.path.relpath(full_path, src_dir)
                    with open(full_path, "rb") as f:
                        files[f"lua/{rel_path}"] = f.read()
        else:
            # Flat fallback
            for root, _, filenames in os.walk(luassert_dir):
                for filename in filenames:
                    if filename.endswith(".lua"):
                        full_path = os.path.join(root, filename)
                        rel_path = os.path.relpath(full_path, luassert_dir)
                        with open(full_path, "rb") as f:
                            files[f"lua/{rel_path}"] = f.read()

    artifact_name = f"luassert-{version}-native-lua54.tar.gz"
    artifact_path = os.path.join(output_dir, artifact_name)
    create_deterministic_tar_gz(files, artifact_path)

    return {
        "name": "luassert",
        "version": version,
        "kind": "lib",
        "description": "Assertion library for Lua",
        "source_hash": blake3_hash_file(raw_tarball),
        "artifact_hash": blake3_hash_file(artifact_path),
        "artifact_path": artifact_path,
        "artifact_bytes": os.path.getsize(artifact_path),
        "artifact_name": artifact_name,
        "compat_runtimes": ["lua54"],
        "lua_abi": "lua54",
        "target": "native",
        "strip_components": 0,
        "provides": {
            "runtime": [],
            "bin": [],
            "headers": [],
            "native_lib": [],
            "lua_module": [{"name": "luassert", "path": "lua/luassert.lua"}],
        },
    }


# ── TOML helpers ───────────────────────────────────────────────────────────
def _toml_inline_array(items: list[dict]) -> str:
    if not items:
        return "[]"
    entries = []
    for item in items:
        pairs = [f'{k} = "{v}"' for k, v in item.items()]
        entries.append("{ " + ", ".join(pairs) + " }")
    return "[" + ", ".join(entries) + "]"


# ── Descriptor / Manifest Writers ────────────────────────────────────────────
def write_descriptor(descriptor_path: str, info: dict) -> None:
    """Write a package descriptor (registry/packages/{name}/{version}/package.toml)."""
    os.makedirs(os.path.dirname(descriptor_path), exist_ok=True)

    h = info["artifact_hash"][3:]  # strip "b3:" prefix
    blob_url = f"blobs/b3/{h[:2]}/{h[2:4]}/{h}.tar.gz"

    # Compute recipe hash from canonical recipe
    recipe = {
        "schema": "moonstone.recipe.v0",
        "kind": "prebuilt-artifact",
        "name": info["name"],
        "version": info["version"],
        "source_hash": info["source_hash"],
        "materializer": "unpack-artifact-v0",
        "target": info["target"],
        "lua_abi": info["lua_abi"],
        "layout": {"strip_components": info["strip_components"]},
        "provides": info["provides"],
    }
    import json
    canonical_recipe = json.dumps(recipe, sort_keys=True, separators=(',', ':'))
    recipe_hash = blake3_hash(canonical_recipe.encode())

    artifact_kind = info["kind"]
    if artifact_kind == "lib":
        artifact_kind = "lua_module"

    lines = [
        "[package]",
        f'name = "{info["name"]}"',
        f'version = "{info["version"]}"',
        f'kind = "{info["kind"]}"',
        f'description = "{info["description"]}"',
        'readme = """',
        f'# {info["name"]}',
        '',
        'This is a synthetic package for Moonstone testing.',
        '"""',
        "",
        "[origin]",
        'kind = "git"',
        f'url = "https://github.com/moonstone-lua/{info["name"]}"',
        "",
        "[compat]",
        f'runtimes = {json.dumps(info["compat_runtimes"])}'
        if info["compat_runtimes"]
        else 'runtimes = []',
        "",
        "[source]",
        'kind = "archive"',
        'format = "tar.gz"',
        f'hash = "{info["source_hash"]}"',
        "",
        "[[artifact]]",
        f'kind = "{artifact_kind}"',
        f'target = "{info["target"]}"',
        f'lua_api = "{info["lua_api"]}"' if info.get("lua_api") else "",
        f'lua_abi = "{info["lua_abi"]}"',
        'format = "tar.gz"',
        f'url = "{blob_url}"',
        f'hash = "{info["artifact_hash"]}"',
        f'recipe_hash = "{recipe_hash}"',
        f'bytes = {info["artifact_bytes"]}',
        "",
        "[artifact.layout]",
        f"strip_components = {info['strip_components']}",
        "",
        "[artifact.provides]",
        f'runtime = {_toml_inline_array(info["provides"]["runtime"])}',
        f'bin = {_toml_inline_array(info["provides"]["bin"])}',
        f'headers = {_toml_inline_array(info["provides"]["headers"])}',
        f'native_lib = {_toml_inline_array(info["provides"]["native_lib"])}',
        f'lua_module = {_toml_inline_array(info["provides"]["lua_module"])}',
        "",
    ]

    with open(descriptor_path, "w") as f:
        f.write("\n".join(lines) + "\n")


def write_store_manifest(manifest_path: str, info: dict) -> None:
    """Write a store manifest (artifacts/{name}-{version}-manifest.toml)."""
    os.makedirs(os.path.dirname(manifest_path), exist_ok=True)

    # Compute deterministic recipe hash from canonical recipe
    recipe = {
        "schema": "moonstone.recipe.v0",
        "name": info["name"],
        "version": info["version"],
        "source_hash": info["source_hash"],
        "materializer": "copy-lua" if info["kind"] == "lib" else "copy-runtime",
        "materializer_version": "0",
        "target": info["target"],
        "lua_abi": info["lua_abi"],
        "layout": {"strip_components": info["strip_components"]},
        "provides": info["provides"],
    }
    import json
    canonical_recipe = json.dumps(recipe, sort_keys=True, separators=(',', ':'))
    recipe_hash = blake3_hash(canonical_recipe.encode())

    lines = [
        "[artifact]",
        f'name = "{info["name"]}"',
        f'version = "{info["version"]}"',
        f'kind = "{info["kind"]}"',
        f'source_hash = "{info["source_hash"]}"',
        f'recipe_hash = "{recipe_hash}"',
        f'artifact_hash = "{info["artifact_hash"]}"',
        f'target = "{info["target"]}"',
        "",
        "[compat]",
        f'runtime = "{info["lua_abi"]}"',
        f'lua_abi = "{info["lua_abi"]}"',
        "",
    ]

    for p in info["provides"]["runtime"]:
        lines.append("[[provides.runtime]]")
        lines.append(f'name = "{p["name"]}"')
        lines.append(f'version = "{p["version"]}"')
        lines.append(f'abi = "{p["abi"]}"')
        lines.append("")

    for p in info["provides"]["bin"]:
        lines.append("[[provides.bin]]")
        lines.append(f'name = "{p["name"]}"')
        lines.append(f'path = "{p["path"]}"')
        lines.append("")

    for p in info["provides"]["headers"]:
        lines.append("[[provides.headers]]")
        lines.append(f'name = "{p["name"]}"')
        lines.append(f'path = "{p["path"]}"')
        lines.append("")

    for p in info["provides"]["native_lib"]:
        lines.append("[[provides.native_lib]]")
        lines.append(f'name = "{p["name"]}"')
        lines.append(f'path = "{p["path"]}"')
        lines.append("")

    for p in info["provides"]["lua_module"]:
        lines.append("[[provides.lua_module]]")
        lines.append(f'name = "{p["name"]}"')
        lines.append(f'path = "{p["path"]}"')
        lines.append("")

    with open(manifest_path, "w") as f:
        f.write("\n".join(lines) + "\n")


# ── Registry Writers ─────────────────────────────────────────────────────────
def write_index(registry_dir: str, artifact_infos: list) -> tuple:
    """Write index.toml and index.sqlite.zst. Returns (index_hash, index_bytes, compact_hash, compact_bytes, content_hash, content_bytes)."""
    index_path = os.path.join(registry_dir, "index.toml")
    sqlite_path = os.path.join(registry_dir, "index.sqlite")
    zst_path = os.path.join(registry_dir, "index.sqlite.zst")

    # ── 1. Write index.toml ────────────────────────────────────────────────
    lines = []
    for info in artifact_infos:
        desc_path = os.path.join(
            registry_dir,
            "packages",
            info["name"],
            info["version"],
            "package.toml",
        )
        desc_hash = blake3_hash_file(desc_path)

        lines.append("[[package]]")
        lines.append(f'name = "{info["name"]}"')
        lines.append(f'version = "{info["version"]}"')
        lines.append(f'kind = "{info["kind"]}"')
        lines.append(
            f'descriptor = "packages/{info["name"]}/{info["version"]}/package.toml"'
        )
        lines.append(f'descriptor_hash = "{desc_hash}"')
        lines.append(f'targets = ["{info["target"]}"]')
        lines.append(f'runtimes = ["{info["lua_abi"]}"]')
        lines.append("")

    with open(index_path, "w") as f:
        f.write("\n".join(lines) + "\n")

    index_hash = blake3_hash_file(index_path)
    index_bytes = os.path.getsize(index_path)

    # ── 2. Build SQLite index ──────────────────────────────────────────────
    if os.path.exists(sqlite_path):
        os.remove(sqlite_path)

    conn = sqlite3.connect(sqlite_path)
    conn.execute("PRAGMA journal_mode = DELETE;")
    conn.execute("PRAGMA synchronous = OFF;")

    conn.executescript("""
    CREATE TABLE packages (
        name TEXT NOT NULL,
        version TEXT NOT NULL,
        kind TEXT NOT NULL,
        descriptor TEXT NOT NULL,
        descriptor_hash TEXT NOT NULL,
        yanked INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (name, version)
    );

    CREATE TABLE package_runtimes (
        name TEXT NOT NULL,
        version TEXT NOT NULL,
        runtime TEXT NOT NULL,
        PRIMARY KEY (name, version, runtime)
    );

    CREATE TABLE package_targets (
        name TEXT NOT NULL,
        version TEXT NOT NULL,
        target TEXT NOT NULL,
        PRIMARY KEY (name, version, target)
    );

    CREATE TABLE artifacts (
        name TEXT NOT NULL,
        version TEXT NOT NULL,
        artifact_hash TEXT NOT NULL,
        target TEXT,
        lua_abi TEXT,
        url TEXT NOT NULL,
        bytes INTEGER,
        format TEXT NOT NULL,
        PRIMARY KEY (name, version, artifact_hash)
    );

    CREATE TABLE provides_lua (
        name TEXT NOT NULL,
        version TEXT NOT NULL,
        artifact_hash TEXT NOT NULL,
        module TEXT NOT NULL,
        path TEXT NOT NULL,
        lua_abi TEXT,
        PRIMARY KEY (artifact_hash, module)
    );

    CREATE TABLE provides_bin (
        name TEXT NOT NULL,
        version TEXT NOT NULL,
        artifact_hash TEXT NOT NULL,
        bin TEXT NOT NULL,
        path TEXT NOT NULL,
        PRIMARY KEY (artifact_hash, bin)
    );

    CREATE TABLE provides_headers (
        name TEXT NOT NULL,
        version TEXT NOT NULL,
        artifact_hash TEXT NOT NULL,
        header TEXT NOT NULL,
        path TEXT NOT NULL,
        PRIMARY KEY (artifact_hash, header)
    );
    """)

    for info in artifact_infos:
        desc_path = f"packages/{info['name']}/{info['version']}/package.toml"
        desc_hash = blake3_hash_file(os.path.join(registry_dir, desc_path))

        conn.execute(
            "INSERT INTO packages (name, version, kind, descriptor, descriptor_hash) VALUES (?, ?, ?, ?, ?);",
            (info["name"], info["version"], info["kind"], desc_path, desc_hash),
        )

        conn.execute(
            "INSERT INTO package_runtimes (name, version, runtime) VALUES (?, ?, ?);",
            (info["name"], info["version"], info["lua_abi"]),
        )

        conn.execute(
            "INSERT INTO package_targets (name, version, target) VALUES (?, ?, ?);",
            (info["name"], info["version"], info["target"]),
        )

        h = info["artifact_hash"][3:]
        blob_url = f"blobs/b3/{h[:2]}/{h[2:4]}/{h}.tar.gz"

        conn.execute(
            "INSERT INTO artifacts (name, version, artifact_hash, target, lua_abi, url, bytes, format) VALUES (?, ?, ?, ?, ?, ?, ?, ?);",
            (info["name"], info["version"], info["artifact_hash"], info["target"], info["lua_abi"], blob_url, info["artifact_bytes"], "tar.gz"),
        )

        for m in info["provides"]["lua_module"]:
            conn.execute(
                "INSERT INTO provides_lua (name, version, artifact_hash, module, path, lua_abi) VALUES (?, ?, ?, ?, ?, ?);",
                (info["name"], info["version"], info["artifact_hash"], m["name"], m["path"], info["lua_abi"]),
            )

        for b in info["provides"]["bin"]:
            conn.execute(
                "INSERT INTO provides_bin (name, version, artifact_hash, bin, path) VALUES (?, ?, ?, ?, ?);",
                (info["name"], info["version"], info["artifact_hash"], b["name"], b["path"]),
            )

        for h_prov in info["provides"]["headers"]:
            conn.execute(
                "INSERT INTO provides_headers (name, version, artifact_hash, header, path) VALUES (?, ?, ?, ?, ?);",
                (info["name"], info["version"], info["artifact_hash"], h_prov["name"], h_prov["path"]),
            )

    conn.commit()
    conn.execute("VACUUM;")
    conn.close()

    # ── 3. Compress with zstd ────────────────────────────────────────────
    if HAS_ZSTD:
        with open(sqlite_path, "rb") as f_in:
            data = f_in.read()
        cctx = zstandard.ZstdCompressor()
        compressed = cctx.compress(data)
        with open(zst_path, "wb") as f_out:
            f_out.write(compressed)
        content_hash = blake3_hash(data)
        content_bytes = len(data)
        compact_hash = blake3_hash(compressed)
        compact_bytes = len(compressed)
        os.remove(sqlite_path)
    else:
        # Fallback: just copy uncompressed and hash both the same
        shutil.copy2(sqlite_path, zst_path)
        content_hash = blake3_hash_file(sqlite_path)
        content_bytes = os.path.getsize(sqlite_path)
        compact_hash = content_hash
        compact_bytes = content_bytes
        os.remove(sqlite_path)

    return index_hash, index_bytes, compact_hash, compact_bytes, content_hash, content_bytes


def write_registry_toml(
    registry_dir: str,
    index_hash: str,
    index_bytes: int,
    compact_hash: str,
    compact_bytes: int,
    content_hash: str,
    content_bytes: int,
) -> None:
    """Write registry.toml with both index.toml and index.compact entries."""
    registry_toml_path = os.path.join(registry_dir, "registry.toml")

    lines = [
        '[registry]',
        'id = "moonstone-synthetic"',
        'name = "Synthetic Test Registry"',
        'protocol = "moonstone.registry.v0"',
        'revision = 1',
        'generated_at = "2026-05-17T00:00:00Z"',
        'min_client = "0.1.0"',
        "",
        "[index]",
        'format = "toml"',
        'url = "index.toml"',
        f'hash = "{index_hash}"',
        f'bytes = {index_bytes}',
        "revision = 1",
        "",
        "[index.compact]",
        'format = "sqlite-zstd"',
        'url = "index.sqlite.zst"',
        f'compressed_hash = "{compact_hash}"',
        f'compressed_bytes = {compact_bytes}',
        f'content_hash = "{content_hash}"',
        f'content_bytes = {content_bytes}',
        "revision = 1",
        "",
        "[blobs]",
        'algorithm = "blake3"',
        'layout = "shard"',
        "",
        "[capabilities]",
        "runtimes = true",
        "artifacts = true",
        "source_packages = true",
        "rocks_bridge = false",
        "private = false",
        "",
    ]

    with open(registry_toml_path, "w") as f:
        f.write("\n".join(lines) + "\n")


# ── Verification ─────────────────────────────────────────────────────────────
def verify_registry(registry_dir: str) -> bool:
    """Verify all hashes in an existing registry."""
    ok = True

    registry_path = os.path.join(registry_dir, "registry.toml")
    index_path = os.path.join(registry_dir, "index.toml")

    if not os.path.exists(registry_path):
        print(f"FAIL: {registry_path} not found")
        return False
    if not os.path.exists(index_path):
        print(f"FAIL: {index_path} not found")
        return False

    # Parse registry.toml for expected index hashes
    expected_index_hash = None
    expected_compact_hash = None
    with open(registry_path, "r") as f:
        in_compact = False
        for line in f:
            line = line.strip()
            if line == "[index.compact]":
                in_compact = True
                continue
            if line.startswith("["):
                in_compact = False
                continue
            if line.startswith("hash =") and not in_compact:
                expected_index_hash = line.split('"')[1]
            if line.startswith("compressed_hash =") and in_compact:
                expected_compact_hash = line.split('"')[1]

    actual_index_hash = blake3_hash_file(index_path)
    if expected_index_hash != actual_index_hash:
        print("FAIL: index.toml hash mismatch")
        print(f"  expected: {expected_index_hash}")
        print(f"  actual:   {actual_index_hash}")
        ok = False
    else:
        print("OK: index.toml hash matches")

    # Verify SQLite compact index
    zst_path = os.path.join(registry_dir, "index.sqlite.zst")
    if os.path.exists(zst_path) and expected_compact_hash:
        actual_compact_hash = blake3_hash_file(zst_path)
        if expected_compact_hash != actual_compact_hash:
            print("FAIL: index.sqlite.zst compressed hash mismatch")
            print(f"  expected: {expected_compact_hash}")
            print(f"  actual:   {actual_compact_hash}")
            ok = False
        else:
            print("OK: index.sqlite.zst compressed hash matches")
            # Try decompress and verify content hash if zstandard available
            if HAS_ZSTD:
                with open(zst_path, "rb") as f:
                    compressed = f.read()
                dctx = zstandard.ZstdDecompressor()
                decompressed = dctx.decompress(compressed)
                actual_content_hash = blake3_hash(decompressed)
                with open(registry_path, "r") as f:
                    for line in f:
                        if line.strip().startswith("content_hash ="):
                            expected_content_hash = line.split('"')[1]
                            if expected_content_hash != actual_content_hash:
                                print("FAIL: index.sqlite.zst content hash mismatch")
                                print(f"  expected: {expected_content_hash}")
                                print(f"  actual:   {actual_content_hash}")
                                ok = False
                            else:
                                print("OK: index.sqlite.zst content hash matches")
                            break
    else:
        print("WARN: index.sqlite.zst not found, skipping compact index verification")

    # Parse index.toml packages
    with open(index_path, "r") as f:
        content = f.read()

    packages = re.findall(
        r"\[\[package\]\]\n(.*?)(?=\n\[\[package\]\]|\Z)",
        content,
        re.DOTALL,
    )

    for pkg_text in packages:
        m_name = re.search(r'name = "([^"]+)"', pkg_text)
        m_version = re.search(r'version = "([^"]+)"', pkg_text)
        m_descriptor = re.search(r'descriptor = "([^"]+)"', pkg_text)
        m_desc_hash = re.search(r'descriptor_hash = "([^"]+)"', pkg_text)

        if not all([m_name, m_version, m_descriptor, m_desc_hash]):
            print("WARN: malformed package entry in index.toml")
            continue

        name = m_name.group(1)
        version = m_version.group(1)
        descriptor = m_descriptor.group(1)
        expected_desc_hash = m_desc_hash.group(1)

        desc_path = os.path.join(registry_dir, descriptor)
        if not os.path.exists(desc_path):
            print(f"FAIL: {name}@{version}: descriptor not found: {desc_path}")
            ok = False
            continue

        actual_desc_hash = blake3_hash_file(desc_path)
        if expected_desc_hash != actual_desc_hash:
            print(f"FAIL: {name}@{version}: descriptor hash mismatch")
            print(f"  expected: {expected_desc_hash}")
            print(f"  actual:   {actual_desc_hash}")
            ok = False
            continue

        print(f"OK: {name}@{version}: descriptor hash matches")

        # Verify blob hash from descriptor
        with open(desc_path, "r") as f:
            desc_content = f.read()

        # Only match hash/url inside the [[artifact]] section
        art_section = desc_content.split('[[artifact]]')[-1] if '[[artifact]]' in desc_content else desc_content
        m_art_hash = re.search(r'^hash = "([^"]+)"', art_section, re.M)
        m_art_url = re.search(r'^url = "([^"]+)"', art_section, re.M)

        if not m_art_hash or not m_art_url:
            print(f"WARN: {name}@{version}: no artifact hash/url in descriptor")
            continue

        blob_path = os.path.join(registry_dir, m_art_url.group(1))
        if not os.path.exists(blob_path):
            print(f"FAIL: {name}@{version}: blob not found: {blob_path}")
            ok = False
            continue

        actual_blob_hash = blake3_hash_file(blob_path)
        if m_art_hash.group(1) != actual_blob_hash:
            print(f"FAIL: {name}@{version}: blob hash mismatch")
            print(f"  expected: {m_art_hash.group(1)}")
            print(f"  actual:   {actual_blob_hash}")
            ok = False
            continue

        print(f"OK: {name}@{version}: blob hash matches")

    return ok


# ── Main ───────────────────────────────────────────────────────────────────
def build_registry(cache_dir: str, output_dir: str) -> int:
    """Build the complete registry."""
    print("Fetching artifacts...")
    fetcher.download_all(cache_dir)

    # Build artifacts
    artifact_infos = []

    for name, info in fetcher.ARTIFACTS.items():
        for version in info["versions"]:
            raw_tarball = os.path.join(cache_dir, f"{name}-{version}.tar.gz")

            if name == "lua":
                artifact_info = build_lua_artifact(
                    raw_tarball, version, output_dir
                )
            elif name == "luajit":
                artifact_info = build_luajit_artifact(
                    raw_tarball, version, output_dir
                )
            elif name == "inspect":
                artifact_info = build_inspect_artifact(
                    raw_tarball, version, output_dir
                )
            elif name == "luassert":
                artifact_info = build_luassert_artifact(
                    raw_tarball, version, output_dir
                )
            else:
                raise ValueError(f"Unknown artifact: {name}")

            artifact_infos.append(artifact_info)

    # Move blobs to registry
    registry_dir = output_dir
    blobs_dir = os.path.join(registry_dir, "blobs", "b3")
    os.makedirs(blobs_dir, exist_ok=True)

    for info in artifact_infos:
        h = info["artifact_hash"][3:]  # strip "b3:" prefix
        shard_dir = os.path.join(blobs_dir, h[:2], h[2:4])
        os.makedirs(shard_dir, exist_ok=True)

        dest_path = os.path.join(shard_dir, f"{h}.tar.gz")
        shutil.move(info["artifact_path"], dest_path)
        info["artifact_path"] = dest_path

        print(f"[registry] blob: {dest_path}")

    # Write descriptors
    for info in artifact_infos:
        desc_path = os.path.join(
            registry_dir,
            "packages",
            info["name"],
            info["version"],
            "package.toml",
        )
        write_descriptor(desc_path, info)
        print(f"[registry] descriptor: {desc_path}")

    # Write index
    index_hash, index_bytes, compact_hash, compact_bytes, content_hash, content_bytes = write_index(registry_dir, artifact_infos)
    print(f"[registry] index.toml: {index_hash} ({index_bytes} bytes)")
    print(f"[registry] index.sqlite.zst: {compact_hash} ({compact_bytes} bytes, content: {content_bytes} bytes)")

    # Write registry.toml
    write_registry_toml(registry_dir, index_hash, index_bytes, compact_hash, compact_bytes, content_hash, content_bytes)
    print("[registry] registry.toml")

    # Write store manifests
    artifacts_dir = os.path.join(output_dir, "artifacts")
    os.makedirs(artifacts_dir, exist_ok=True)

    for info in artifact_infos:
        manifest_path = os.path.join(
            artifacts_dir, f"{info['name']}-{info['version']}-manifest.toml"
        )
        write_store_manifest(manifest_path, info)
        print(f"[registry] manifest: {manifest_path}")

    print(f"\nRegistry built at: {registry_dir}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Build a faithful Moonstone registry"
    )
    parser.add_argument(
        "--cache-dir",
        default="sandbox/.cache",
        help="Cache directory for raw tarballs",
    )
    parser.add_argument(
        "--output-dir",
        default="sandbox",
        help="Output directory for registry",
    )
    parser.add_argument(
        "--verify",
        metavar="REGISTRY_DIR",
        help="Verify an existing registry",
    )
    parser.add_argument(
        "--clean",
        action="store_true",
        help="Remove output directory before building",
    )
    args = parser.parse_args()

    if args.verify:
        ok = verify_registry(args.verify)
        return 0 if ok else 1

    if args.clean and os.path.exists(args.output_dir):
        print(f"Removing {args.output_dir}")
        shutil.rmtree(args.output_dir)

    os.makedirs(args.output_dir, exist_ok=True)

    return build_registry(args.cache_dir, args.output_dir)


if __name__ == "__main__":
    sys.exit(main())
