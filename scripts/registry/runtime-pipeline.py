import asyncio
import aiohttp
import tarfile
import shutil
import os
import json
import logging
import hashlib
import blake3
from pathlib import Path
from typing import List, Optional, Dict, Any

# Configure logging
logging.basicConfig(level=logging.INFO, format='%(asctime)s - %(levelname)s - %(message)s')
logger = logging.getLogger("moonstone-pipeline")

# ═══════════════════════════════════════════════════════════════════════════════
# Build Strategies (The "Heuristics")
# ═══════════════════════════════════════════════════════════════════════════════

class BuildStrategy:
    """Base class for handling different runtime layouts and build systems."""
    name: str = "generic"

    async def can_handle(self, work_dir: Path) -> bool:
        raise NotImplementedError

    async def build(self, work_dir: Path, target: str, install_dir: Path, pipeline: 'RuntimePipeline') -> bool:
        """Executes the build process for a specific target."""
        raise NotImplementedError

class PucLuaStrategy(BuildStrategy):
    name = "puc-lua"

    async def can_handle(self, work_dir: Path) -> bool:
        src_dir = work_dir / "src"
        makefile = work_dir / "Makefile"
        return src_dir.exists() and (src_dir / "lapi.c").exists() and makefile.exists()

    async def build(self, work_dir: Path, target: str, install_dir: Path, pipeline: 'RuntimePipeline') -> bool:
        logger.info(f"Building PUC Lua for {target} in {work_dir}")
        
        # Use zig toolchain for everything
        cc = pipeline.get_zig_cc(target)
        ar = f"zig ar rcu"
        ranlib = f"zig ranlib"

        # Lua flags for relocatability and avoiding local dependencies (like readline)
        # We use LUA_USE_POSIX for most unix-like targets
        cflags = "-fPIC -O2"
        if "linux" in target:
            cflags += " -DLUA_USE_LINUX"
        elif "darwin" in target or "apple" in target:
            cflags += " -DLUA_USE_MACOSX"
        elif "freebsd" in target:
            cflags += " -DLUA_USE_POSIX -DLUA_USE_DLOPEN"
        
        cmd = [
            "make",
            "all",
            f"CC={cc}",
            f"AR={ar}",
            f"RANLIB={ranlib}",
            f"MYCFLAGS={cflags}",
            "MYLIBS=", # Disable -lreadline -lhistory -lncurses
        ]
        
        proc = await asyncio.create_subprocess_exec(*cmd, cwd=work_dir / "src", stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        stdout, stderr = await proc.communicate()
        if proc.returncode != 0:
            logger.error(f"Build failed for {target}:\n{stderr.decode()}")
            return False

        # Create installation structure manually to ensure it exists and matches Moonstone
        for sub in ["bin", "include", "lib"]:
            (install_dir / sub).mkdir(parents=True, exist_ok=True)
        
        # Manual "install" to have full control
        src = work_dir / "src"
        shutil.copy2(src / "lua", install_dir / "bin" / "lua")
        shutil.copy2(src / "luac", install_dir / "bin" / "luac")
        shutil.copy2(src / "liblua.a", install_dir / "lib" / "liblua.a")
        for h in ["lua.h", "luaconf.h", "lualib.h", "lauxlib.h", "lua.hpp"]:
            shutil.copy2(src / h, install_dir / "include" / h)

        return True

class LuaJitStrategy(BuildStrategy):
    name = "luajit"

    async def can_handle(self, work_dir: Path) -> bool:
        return (work_dir / "src" / "lj_obj.h").exists()

    async def build(self, work_dir: Path, target: str, install_dir: Path, pipeline: 'RuntimePipeline') -> bool:
        if "riscv64" in target:
            logger.warning(f"Skipping LuaJIT build for {target} (unsupported)")
            return False

        logger.info(f"Building LuaJIT for {target} in {work_dir}")
        cc = pipeline.get_zig_cc(target)
        ar = f"zig ar"
        
        # Ensure install_dir is absolute for Makefile
        abs_install_dir = install_dir.absolute()
        
        # LuaJIT needs a host compiler to build its minilua/buildvm tools
        cmd = [
            "make", 
            "-j",
            "amalg", # Amalgamated build is more robust for cross-compilation
            f"CC={cc}", 
            f"TARGET_AR={ar} rcus",
            f"TARGET_STRIP=true", # Zig doesn't have a direct 'strip' subcommand like this
            f"TARGET_RANLIB=zig ranlib",
            "HOST_CC=cc", 
            f"PREFIX={abs_install_dir}", 
            "BUILDMODE=static",
            "XCFLAGS=-DLUAJIT_NO_UNWIND -fno-stack-protector" # Disable unwinding to fix linking errors
        ]
        
        # Add some common flags for cross-compilation linking issues
        if "linux" in target:
            cmd.append("TARGET_SYS=Linux")
            cmd.append("TARGET_LDFLAGS=-lm -ldl")
        elif "macos" in target or "darwin" in target:
            cmd.append("TARGET_SYS=Darwin")
            cmd.append("TARGET_LDFLAGS=-lm")
            
        proc = await asyncio.create_subprocess_exec(*cmd, cwd=work_dir, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        stdout, stderr = await proc.communicate()
        if proc.returncode != 0:
            logger.error(f"Build failed for {target}:\n{stderr.decode()}")
            return False

        # Use -j1 for install to avoid race conditions in Makefile
        install_proc = await asyncio.create_subprocess_exec("make", "install", f"PREFIX={abs_install_dir}", "BUILDMODE=static", "-j1", cwd=work_dir)
        await install_proc.wait()
        if install_proc.returncode != 0:
            return False

        luajit_bins = sorted((install_dir / "bin").glob("luajit*"))
        if not luajit_bins:
            logger.error("LuaJIT install did not provide a launcher")
            return False
        launcher = install_dir / "bin" / "lua"
        if launcher.exists() or launcher.is_symlink():
            launcher.unlink()
        launcher.symlink_to(luajit_bins[0].name)

        required_headers = ["lauxlib.h", "luajit.h"]
        include_root = install_dir / "include"
        missing_headers = [header for header in required_headers if not any(include_root.rglob(header))]
        has_static_lib = any((install_dir / "lib").glob("libluajit*.a"))
        if missing_headers or not has_static_lib:
            logger.error(
                "LuaJIT install is incomplete: missing headers=%s static_library=%s",
                missing_headers,
                has_static_lib,
            )
            return False
        return True

# ═══════════════════════════════════════════════════════════════════════════════
# Pipeline Orchestrator
# ═══════════════════════════════════════════════════════════════════════════════

class RuntimePipeline:
    def __init__(self, workspace: Path, registry_url: str, token: str):
        self.workspace = workspace
        self.registry_url = registry_url
        self.token = token
        self.strategies: List[BuildStrategy] = [PucLuaStrategy(), LuaJitStrategy()]
        self.targets = [
            "x86_64-linux-gnu",
            "aarch64-linux-gnu",
            "x86_64-linux-musl",
            "aarch64-linux-musl",
            "x86_64-macos-none",
            "aarch64-macos-none",
        ]

    def get_zig_cc(self, target: str) -> str:
        """Returns the zig cc command for the target."""
        return f"zig cc -target {target}"

    def compute_content_hash(self, files_dir: Path) -> str:
        """Computes the Moonstone Blake3 content hash for a directory."""
        hasher = blake3.blake3()
        # Sort files to ensure deterministic hashing
        for root, dirs, files in os.walk(files_dir):
            dirs.sort()
            for file in sorted(files):
                file_path = Path(root) / file
                rel_path = file_path.relative_to(files_dir)
                hasher.update(str(rel_path).encode())
                with open(file_path, "rb") as f:
                    while chunk := f.read(8192):
                        hasher.update(chunk)
        return f"b3:{hasher.hexdigest()}"

    def package_artifact(self, files_dir: Path, output_tar: Path) -> int:
        """Compresses the files directory into a tar.zst archive."""
        import subprocess
        # Use subprocess for deterministic-ish tar if possible, or just standard tar
        # We use -I zstd for compression
        cmd = ["tar", "-I", "zstd", "-cf", str(output_tar), "-C", str(files_dir), "."]
        subprocess.run(cmd, check=True)
        return output_tar.stat().st_size

    def stage_artifact(self, name: str, version: str, target: str, descriptor: str, tar_path: Path):
        """Moves the artifact and its descriptor to a local staging area for QA."""
        staging_dir = self.workspace / "staging" / name / version / target
        staging_dir.mkdir(parents=True, exist_ok=True)
        
        # Save Descriptor
        with open(staging_dir / "package.toml", "w") as f:
            f.write(descriptor)
        
        # Move Tarball
        shutil.copy2(tar_path, staging_dir / tar_path.name)
        
        logger.info(f"Staged artifact for {target} at {staging_dir}")

    def commit_to_registry(self, registry_root: Path):
        """Moves all staged artifacts into the real registry structure."""
        staging_root = self.workspace / "staging"
        if not staging_root.exists():
            logger.warning("No staged artifacts to commit.")
            return

        for name_dir in staging_root.iterdir():
            if not name_dir.is_dir(): continue
            name = name_dir.name
            for version_dir in name_dir.iterdir():
                if not version_dir.is_dir(): continue
                version = version_dir.name
                
                # We need to merge all targets into one package.toml
                # In Moonstone, a package.toml can have multiple [[artifact]] entries
                registry_pkg_dir = registry_root / "packages" / name / version
                registry_pkg_dir.mkdir(parents=True, exist_ok=True)
                
                final_package_toml = registry_pkg_dir / "package.toml"
                
                # Initialize or read existing package.toml
                merged_descriptor = ""
                existing_artifacts = set()
                
                if final_package_toml.exists():
                    merged_descriptor = final_package_toml.read_text()
                    # Simple heuristic to find already present targets
                    for line in merged_descriptor.split("\n"):
                        if line.startswith('target = "'):
                            existing_artifacts.add(line.split('"')[1])

                for target_dir in version_dir.iterdir():
                    if not target_dir.is_dir(): continue
                    target = target_dir.name
                    
                    staged_toml_path = target_dir / "package.toml"
                    staged_toml = staged_toml_path.read_text()
                    
                    # Extract artifact hash and file name
                    tar_path = next(target_dir.glob("*.tar.zst"))
                    # Artifact hash is in the staged toml
                    import re
                    hash_match = re.search(r'hash = "(b3:[a-f0-9]+)"', staged_toml)
                    if not hash_match: continue
                    full_hash = hash_match.group(1)
                    h = full_hash[3:] # strip b3:
                    
                    # Move blob to registry sharded storage
                    blob_dest_dir = registry_root / "blobs" / "b3" / h[:2] / h[2:4]
                    blob_dest_dir.mkdir(parents=True, exist_ok=True)
                    blob_dest_path = blob_dest_dir / f"{h}.tar.zst"
                    shutil.copy2(tar_path, blob_dest_path)
                    
                    # If it's the first target, take the whole package section
                    if not merged_descriptor:
                        # Extract [package]
                        package_section = re.search(r'(\[package\].*?)\n\n\[\[artifact\]\]', staged_toml, re.S)
                        if package_section:
                            merged_descriptor = package_section.group(1) + "\n\n"
                        else:
                            # Fallback if regex fails
                            merged_descriptor = staged_toml.split("[[artifact]]")[0] + "\n\n"
                    
                    # Add [[artifact]] section if not already present
                    if target not in existing_artifacts:
                        # Extract the [[artifact]] block and anything following it until next double newline
                        artifact_section = re.search(r'(\[\[artifact\]\].*?)(?:\n\n|\Z)', staged_toml, re.S)
                        if artifact_section:
                            merged_descriptor += artifact_section.group(1).strip() + "\n\n"
                            existing_artifacts.add(target)

                final_package_toml.write_text(merged_descriptor)
                logger.info(f"Committed {name}@{version} to registry")

    async def process_version(self, name: str, version: str, url: str):
        logger.info(f"Processing {name}@{version}")
        version_dir = self.workspace / f"{name}-{version}"
        version_dir.mkdir(parents=True, exist_ok=True)

        tarball_path = version_dir / "source.tar.gz"
        async with aiohttp.ClientSession() as session:
            async with session.get(url) as resp:
                if resp.status != 200: return
                with open(tarball_path, "wb") as f: f.write(await resp.read())

        extract_dir = version_dir / "src_extracted"
        extract_dir.mkdir(exist_ok=True)
        with tarfile.open(tarball_path, "r:gz") as tar: tar.extractall(path=extract_dir)

        actual_root = extract_dir
        contents = list(extract_dir.iterdir())
        if len(contents) == 1 and contents[0].is_dir(): actual_root = contents[0]

        matched_strategy = None
        for s in self.strategies:
            if await s.can_handle(actual_root):
                matched_strategy = s
                break

        if not matched_strategy:
            logger.error(f"No strategy found for {name}@{version}")
            return

        tasks = [self.handle_target(matched_strategy, actual_root, target, version_dir, name, version) for target in self.targets]
        await asyncio.gather(*tasks)

    async def handle_target(self, strategy: BuildStrategy, src_dir: Path, target: str, version_dir: Path, name: str, version: str):
        target_dir = version_dir / target
        install_dir = target_dir / "install"
        install_dir.mkdir(parents=True, exist_ok=True)

        build_dir = target_dir / "build"
        if build_dir.exists(): shutil.rmtree(build_dir)
        shutil.copytree(src_dir, build_dir)

        if not await strategy.build(build_dir, target, install_dir, self):
            logger.error(f"Build failed for {target}")
            return

        artifact_dir = target_dir / "artifact"
        if artifact_dir.exists(): shutil.rmtree(artifact_dir)
        files_dir = artifact_dir / "files"
        files_dir.mkdir(parents=True, exist_ok=True)

        for sub in ["bin", "include", "lib"]:
            if (install_dir / sub).exists(): shutil.copytree(install_dir / sub, files_dir / sub)

        content_hash = self.compute_content_hash(files_dir)
        output_tar = target_dir / f"{name}-{version}-{target}.tar.zst"
        bytes_size = self.package_artifact(files_dir, output_tar)

        artifact_url = f"https://artifacts.moonstone.sh/runtimes/{output_tar.name}"
        lua_abi = version if "luajit" not in name else "5.1"

        # Generate Descriptor TOML
        descriptor = f"""[package]
name = "{name}"
version = "{version}"
kind = "runtime"

[[artifact]]
target = "{target}"
lua_abi = "{lua_abi}"
format = "tar.zst"
url = "{artifact_url}"
hash = "{content_hash}"
recipe_hash = "recipe:{hashlib.sha256(target.encode()).hexdigest()}"
bytes = {bytes_size}

[artifact.layout]
strip_components = 1

[compat]
target = "{target}"
luaAbi = "{lua_abi}"
"""
        self.stage_artifact(name, version, target, descriptor, output_tar)

async def main():
    workspace = Path("./tmp/pipeline-workspace")
    staging_root = workspace / "staging"
    if staging_root.exists():
        shutil.rmtree(staging_root)
    workspace.mkdir(parents=True, exist_ok=True)
    
    pipeline = RuntimePipeline(
        workspace=workspace,
        registry_url="https://registry.moonstone.sh/api/v1",
        token=os.environ.get("MOONSTONE_PIPELINE_TOKEN", "stub")
    )
    # Process PUC Lua
    await pipeline.process_version("lua", "5.4.7", "https://www.lua.org/ftp/lua-5.4.7.tar.gz")
    
    # Process an immutable v2.1 production snapshot, not the obsolete beta3 tag.
    await pipeline.process_version("luajit", "2.1.1783773675", "https://github.com/LuaJIT/LuaJIT/archive/3c4f9fe2052b8d08a917ac0d5f38563f0297b5a3.tar.gz")

    # Commit to registry
    pipeline.commit_to_registry(Path("./registry"))
    
    logger.info("Pipeline complete. Run 'bun run registry:load' on the host to update the database.")

if __name__ == "__main__":
    asyncio.run(main())
