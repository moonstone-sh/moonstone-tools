#!/usr/bin/env python3
from __future__ import annotations

import argparse
import io
import os
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
from pathlib import Path


SCRIPT_DIR = Path(__file__).resolve().parent
ARTIFACTS_DIR = SCRIPT_DIR / "artifacts"
DEFAULT_REGISTRY_URL = "https://registry.moonstone.sh/api/registry/v0/publish"
TOOLS_ROOT = SCRIPT_DIR.parents[1]


def run(args: list[str], **kwargs) -> subprocess.CompletedProcess:
    return subprocess.run(args, check=True, **kwargs)


def b3_file(path: Path) -> str:
    b3sum = shutil.which("b3sum")
    if b3sum:
        result = run([b3sum, "--no-names", str(path)], capture_output=True, text=True)
        return "b3:" + result.stdout.strip()
    try:
        import blake3  # type: ignore
    except ImportError as exc:
        raise SystemExit("error: install blake3 or provide b3sum on PATH") from exc
    hasher = blake3.blake3()
    with path.open("rb") as source:
        while chunk := source.read(1024 * 1024):
            hasher.update(chunk)
    return "b3:" + hasher.hexdigest()


def b3_bytes(value: bytes) -> str:
    b3sum = shutil.which("b3sum")
    if b3sum:
        result = run([b3sum, "--no-names"], input=value, capture_output=True)
        return "b3:" + result.stdout.decode().strip()
    try:
        import blake3  # type: ignore
    except ImportError as exc:
        raise SystemExit("error: install blake3 or provide b3sum on PATH") from exc
    return "b3:" + blake3.blake3(value).hexdigest()


def fetch(url: str, dest: Path) -> Path:
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists():
        return dest
    print(f"Fetching {url}")
    with urllib.request.urlopen(url) as response, dest.open("wb") as output:
        shutil.copyfileobj(response, output)
    return dest


def extract_archive(archive: Path, dest: Path) -> None:
    suffixes = "".join(archive.suffixes)
    if suffixes.endswith(".tar.gz") or suffixes.endswith(".tgz"):
        with tarfile.open(archive, "r:gz") as tar:
            tar.extractall(dest)
        return
    if suffixes.endswith(".tar.xz"):
        with tarfile.open(archive, "r:xz") as tar:
            tar.extractall(dest)
        return
    if archive.suffix == ".zip":
        shutil.unpack_archive(str(archive), str(dest), "zip")
        return
    if archive.suffix == ".AppImage":
        appimage = dest / "bin" / "love"
        appimage.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(archive, appimage)
        appimage.chmod(appimage.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        return
    raise SystemExit(f"error: unsupported archive format: {archive}")


def only_child_dir(root: Path) -> Path | None:
    children = [p for p in root.iterdir() if p.name not in {"__MACOSX"}]
    if len(children) == 1 and children[0].is_dir():
        return children[0]
    return None


def copy_tree_contents(source: Path, dest: Path) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    for child in sorted(source.iterdir(), key=lambda p: p.name):
        target = dest / child.name
        if child.is_dir() and not child.is_symlink():
            shutil.copytree(child, target, symlinks=True, dirs_exist_ok=True)
        else:
            shutil.copy2(child, target, follow_symlinks=False)


def normalize_love_root(source: Path, files_dir: Path, target: str) -> str:
    files_dir.mkdir(parents=True, exist_ok=True)
    source = source.resolve()
    love_bin = files_dir / "bin" / "love"
    love_bin.parent.mkdir(parents=True, exist_ok=True)

    if source.is_file():
        archive_root = files_dir / ".extract"
        archive_root.mkdir()
        extract_archive(source, archive_root)
        child = only_child_dir(archive_root)
        source = child or archive_root

    app_candidates = sorted(source.glob("*.app")) if source.is_dir() else []
    if app_candidates:
        app = app_candidates[0]
        app_dest = files_dir / "libexec" / app.name
        shutil.copytree(app, app_dest, symlinks=True, dirs_exist_ok=True)
        macos_dir = app_dest / "Contents" / "MacOS"
        executables = [p for p in macos_dir.iterdir() if p.is_file()] if macos_dir.exists() else []
        love_exec = next((p for p in executables if p.name.lower() == "love"), executables[0] if executables else None)
        if not love_exec:
            raise SystemExit(f"error: could not find executable in {app}/Contents/MacOS")
        love_bin.symlink_to(Path("..") / "libexec" / app_dest.name / "Contents" / "MacOS" / love_exec.name)
        return str(Path("bin") / "love")

    if (source / "love").exists():
        copy_tree_contents(source, files_dir)
        love_bin = files_dir / "bin" / "love"
        if not love_bin.exists():
            (files_dir / "bin").mkdir(exist_ok=True)
            love_bin.symlink_to(Path("..") / "love")
        love_bin.chmod(love_bin.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        return str(Path("bin") / "love")

    if (source / "bin" / "love").exists():
        copy_tree_contents(source, files_dir)
        (files_dir / "bin" / "love").chmod((files_dir / "bin" / "love").stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        return str(Path("bin") / "love")

    exe_candidates = list(source.rglob("love.exe")) + list(source.rglob("love"))
    if exe_candidates:
        root = exe_candidates[0].parent
        copy_tree_contents(root, files_dir)
        executable = files_dir / exe_candidates[0].name
        if executable.name == "love.exe":
            love_bin.symlink_to(Path("..") / "love.exe")
        elif executable != love_bin:
            love_bin.symlink_to(Path("..") / executable.relative_to(files_dir))
        love_bin.chmod(love_bin.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        return str(Path("bin") / "love")

    raise SystemExit(f"error: could not locate LÖVE executable in {source}")


def add_deterministic_tar_entry(tar: tarfile.TarFile, path: Path, arcname: str) -> None:
    info = tar.gettarinfo(str(path), arcname)
    info.uid = 0
    info.gid = 0
    info.uname = "root"
    info.gname = "root"
    info.mtime = 0
    if path.is_symlink():
        info.type = tarfile.SYMTYPE
        info.linkname = os.readlink(path)
        info.size = 0
        tar.addfile(info)
    elif path.is_file():
        with path.open("rb") as source:
            tar.addfile(info, source)
    else:
        tar.addfile(info)


def write_tar_zst(source_dir: Path, out_path: Path) -> None:
    zstd = shutil.which("zstd")
    if not zstd:
        raise SystemExit("error: zstd is required to create .tar.zst artifacts")
    tar_bytes = io.BytesIO()
    with tarfile.open(fileobj=tar_bytes, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for path in sorted(source_dir.rglob("*"), key=lambda p: p.as_posix()):
            rel = path.relative_to(source_dir).as_posix()
            add_deterministic_tar_entry(tar, path, rel)
    result = run([zstd, "-q", "-c"], input=tar_bytes.getvalue(), capture_output=True)
    out_path.write_bytes(result.stdout)


def content_hash(files_dir: Path) -> str:
    payload = bytearray()
    for path in sorted(files_dir.rglob("*"), key=lambda p: p.as_posix()):
        if path.is_dir():
            continue
        rel = path.relative_to(files_dir).as_posix().encode()
        payload.extend(rel)
        payload.append(0)
        if path.is_symlink():
            payload.extend(b"link:")
            payload.extend(os.readlink(path).encode())
        else:
            payload.extend(path.read_bytes())
        payload.append(0)
    return b3_bytes(bytes(payload))


def target_to_default_url(version: str, target: str) -> str:
    base = f"https://github.com/love2d/love/releases/download/{version}"
    mapping = {
        "x86_64-macos": f"{base}/love-{version}-macos.zip",
        "aarch64-macos": f"{base}/love-{version}-macos.zip",
        "x86_64-windows": f"{base}/love-{version}-win64.zip",
        "x86-windows": f"{base}/love-{version}-win32.zip",
        "x86_64-linux": f"{base}/love-{version}-x86_64.AppImage",
    }
    if target not in mapping:
        raise SystemExit(f"error: no default LÖVE download URL for target {target}; pass --source")
    return mapping[target]


def descriptor_for(name: str, version: str, artifacts: list[dict[str, object]]) -> str:
    lines = [
        "[package]",
        f'name = "{name}"',
        f'version = "{version}"',
        'kind = "runtime"',
        'description = "LÖVE runtime packaged for Moonstone"',
        "",
    ]
    for art in artifacts:
        target = art["target"]
        blob_hash = art["blob_hash"]
        recipe_hash = art["recipe_hash"]
        bytes_size = art["bytes"]
        love_bin = art["love_bin"]
        lines.extend([
            "[[artifacts]]",
            'kind = "runtime"',
            f'target = "{target}"',
            'lua_api = "lua51"',
            'lua_abi = "lua51"',
            'format = "tar.zst"',
            f'url = "https://registry.moonstone.sh/registry/v0/blobs/placeholder/{blob_hash}"',
            f'hash = "{blob_hash}"',
            f'bytes = {bytes_size}',
            f'recipe_hash = "{recipe_hash}"',
            "",
            "[artifacts.materialize]",
            'type = "archive"',
            "",
            "[[artifacts.provides]]",
            'kind = "runtime"',
            f'name = "{name}"',
            f'version = "{version}"',
            'lua_abi = "lua51"',
            "",
            "[[artifacts.provides]]",
            'kind = "bin"',
            'name = "love"',
            f'path = "{love_bin}"',
            "",
        ])
    return "\n".join(lines)


def publish(descriptor_path: Path, artifact_paths: list[Path], token: str, registry_url: str) -> None:
    curl = shutil.which("curl")
    if not curl:
        raise SystemExit("error: curl is required to publish")
    args = [
        curl,
        "-fsSL",
        "-X",
        "POST",
        "-H",
        f"Authorization: Bearer {token}",
        "-F",
        f"descriptor=<{descriptor_path}",
    ]
    for artifact in artifact_paths:
        args.extend(["-F", f"blob=@{artifact}"])
    args.append(registry_url)
    run(args)


def run_ballad_runtime_registry(args: argparse.Namespace) -> bool:
    moon = shutil.which("moon")
    if not moon:
        return False
    partiture = SCRIPT_DIR / "runtime-registry.partiture.lua"
    env = os.environ.copy()
    env.update({
        "RUNTIME_NAME": args.name,
        "RUNTIME_VERSION": args.version,
        "RUNTIME_ARTIFACTS_DIR": str(args.out_dir.resolve()),
        "RUNTIME_REGISTRY_OUT": str(args.out_dir.resolve()),
        "RUNTIME_LUA_ABI": args.lua_abi or "lua51",
        "RUNTIME_LUA_API": args.lua_api or "lua51",
        "RUNTIME_PUBLISH": "1" if args.publish else "0",
        "MOONSTONE_PUBLISH_URL": args.registry_url,
    })
    if args.token:
        env["MOONSTONE_PUBLISH_TOKEN"] = args.token
    result = subprocess.run(
        [moon, "exec", "ballad", "--", "play", str(partiture)],
        cwd=TOOLS_ROOT,
        env=env,
    )
    return result.returncode == 0


def parse_source(values: list[str]) -> dict[str, str]:
    result: dict[str, str] = {}
    for value in values:
        if "=" not in value:
            raise SystemExit("error: --source must be TARGET=PATH_OR_URL")
        target, source = value.split("=", 1)
        result[target] = source
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description="Package and optionally publish LÖVE runtime artifacts for Moonstone")
    parser.add_argument("version_arg", nargs="?", help="LÖVE version, e.g. 11.5")
    parser.add_argument("--version", default=os.environ.get("RUNTIME_VERSION", ""), help="LÖVE version, e.g. 11.5; defaults to RUNTIME_VERSION")
    parser.add_argument("--name", default="love", help="Moonstone runtime package name")
    parser.add_argument("--target", action="append", default=[], help="Target to package; repeatable")
    parser.add_argument("--source", action="append", default=[], help="TARGET=PATH_OR_URL for a prepared root or upstream archive")
    parser.add_argument("--out-dir", type=Path, default=ARTIFACTS_DIR, help="Artifact output directory")
    parser.add_argument("--descriptor", type=Path, default=None, help="Descriptor output path")
    parser.add_argument("--publish", action="store_true", help="Publish descriptor and blobs to Moonstone")
    parser.add_argument("--token", default=os.environ.get("MOONSTONE_PUBLISH_TOKEN", ""), help="Publish token; defaults to MOONSTONE_PUBLISH_TOKEN")
    parser.add_argument("--registry-url", default=os.environ.get("MOONSTONE_PUBLISH_URL", DEFAULT_REGISTRY_URL))
    parser.add_argument("--lua-abi", default="lua51", help="Runtime Lua ABI for descriptor generation")
    parser.add_argument("--lua-api", default="lua51", help="Runtime Lua API for descriptor generation")
    parser.add_argument("--no-ballad", action="store_true", help="Use the legacy internal descriptor writer instead of Ballad")
    parser.add_argument("--keep-work", action="store_true", help="Keep temporary normalized files for inspection")
    args = parser.parse_args()
    if not args.version:
        args.version = args.version_arg or ""
    if not args.version:
        parser.error("pass --version 11.5, a positional version like 11.5, or set RUNTIME_VERSION")

    sources = parse_source(args.source)
    targets = args.target or sorted(sources)
    if not targets:
        raise SystemExit("error: pass at least one --target or --source TARGET=PATH_OR_URL")

    args.out_dir.mkdir(parents=True, exist_ok=True)
    descriptor_path = args.descriptor or args.out_dir / f"{args.name}-{args.version}-package.toml"
    artifacts: list[dict[str, object]] = []
    artifact_paths: list[Path] = []

    work_root_obj = tempfile.TemporaryDirectory(prefix="moonstone-love-")
    work_root = Path(work_root_obj.name)
    try:
        for target in targets:
            source_value = sources.get(target) or target_to_default_url(args.version, target)
            target_work = work_root / target
            target_work.mkdir(parents=True)
            if source_value.startswith("http://") or source_value.startswith("https://"):
                archive_name = source_value.rsplit("/", 1)[-1]
                source_path = fetch(source_value, SCRIPT_DIR / "src" / archive_name)
            else:
                source_path = Path(source_value).expanduser().resolve()
                if not source_path.exists():
                    raise SystemExit(f"error: source does not exist: {source_path}")

            files_dir = target_work / "files"
            love_bin = normalize_love_root(source_path, files_dir, target)
            archive_path = args.out_dir / f"{args.name}-{args.version}-{target}.tar.zst"
            write_tar_zst(files_dir, archive_path)
            blob_hash = b3_file(archive_path)
            recipe_hash = b3_bytes(f"recipe-{args.name}-{args.version}-{target}-love-runtime".encode())
            content = content_hash(files_dir)
            (archive_path.with_suffix(archive_path.suffix + ".hash")).write_text(content + "\n", encoding="utf-8")
            (archive_path.with_suffix(archive_path.suffix + ".blob.hash")).write_text(blob_hash + "\n", encoding="utf-8")
            artifact_paths.append(archive_path)
            artifacts.append({
                "target": target,
                "blob_hash": blob_hash,
                "recipe_hash": recipe_hash,
                "bytes": archive_path.stat().st_size,
                "love_bin": love_bin,
            })
            print(f"Created {archive_path} ({blob_hash})")
            if args.keep_work:
                keep_dir = args.out_dir / f"{args.name}-{args.version}-{target}.files"
                if keep_dir.exists():
                    shutil.rmtree(keep_dir)
                shutil.copytree(files_dir, keep_dir, symlinks=True)
                print(f"Kept normalized files in {keep_dir}")

        if not args.no_ballad:
            if run_ballad_runtime_registry(args):
                return
            print("warning: Ballad runtime registry generation failed; falling back to legacy descriptor writer", file=sys.stderr)

        descriptor_path.write_text(descriptor_for(args.name, args.version, artifacts), encoding="utf-8")
        print(f"Descriptor written to {descriptor_path}")
        if args.publish:
            if not args.token:
                raise SystemExit("error: --publish requires --token or MOONSTONE_PUBLISH_TOKEN")
            publish(descriptor_path, artifact_paths, args.token, args.registry_url)
            print(f"Published {args.name} {args.version} to {args.registry_url}")
    finally:
        if args.keep_work:
            print(f"Temporary work was copied before cleanup: {work_root}")
        work_root_obj.cleanup()


if __name__ == "__main__":
    main()
