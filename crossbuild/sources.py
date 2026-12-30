"""不同工具链共用源码，单个源的更新与构建互斥。"""
from contextlib import contextmanager
from dataclasses import replace
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

CACHE = Path(__file__).resolve().parent / "out" / "cache"


def key(*values):
    return hashlib.sha256(json.dumps(values, sort_keys=True).encode()).hexdigest()[:16]


def with_version(pkg, version, archive_stem=None):
    """在选择缓存、预取和构建前解析同一份源码版本。"""
    if pkg.git_url:
        # 与 Bash 入口共用 git[:REF] 解析和引用校验。
        lib = Path(__file__).resolve().parents[1] / "lib.sh"
        result = subprocess.run(
            ["bash", "-c", 'set -e; source "$1"; parse_git_ver "$2"; printf "%s" "$_GIT_REF"',
             "git-version", lib, version], capture_output=True, text=True)
        if result.returncode:
            raise ValueError(f"{pkg.name}: 需要 git 或 git:REF，{result.stderr.strip()}")
        return replace(pkg, version=version, git_ref=result.stdout)

    if version == "git" or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._+-]*", version):
        raise ValueError(f"{pkg.name}: 归档版本无效: {version}")
    updated = replace(pkg, version=version)
    if archive_stem:
        updated.archive_stem = archive_stem(version)
    if not updated.archive_name or (pkg.version != version and updated.archive_name == pkg.archive_name):
        raise ValueError(f"{pkg.name}: 配方的归档文件名未随版本变化")
    return updated


def validate_paths(engine):
    """在创建目录、锁和编译器入口之前检查实际路径，包括符号链接。"""
    args = engine.args
    external = getattr(args, "src_dir", None) or getattr(args, "v8_root", None)
    if not external:
        return
    src = Path(external).resolve(strict=True)
    if not src.is_dir():
        raise ValueError(f"源码目录无效: {src}")
    paths = [engine.work_dir, engine.build_base, engine.log_dir, engine.install_dir,
             engine.download_dir, CACHE]
    if args.manifest:
        paths.append(Path(args.manifest))
    for path in paths:
        if path and path.resolve().is_relative_to(src):
            raise ValueError(f"输出目录不能位于外部源码内: {path}")


def archive_dir(filename):
    for ext in (".tar.gz", ".tar.bz2", ".tar.xz", ".tgz"):
        if filename.endswith(ext):
            return filename[:-len(ext)]
    return filename.rsplit(".", 1)[0]


def lock_path(src):
    return CACHE / "locks" / (key(str(src.resolve())) + ".lock")


@contextmanager
def checkout(engine, pkg):
    args = engine.args
    external = args.src_dir or args.v8_root
    identity = key(pkg.git_url, pkg.git_ref, pkg.git_recursive, pkg.source_url,
                   pkg.archive_name, pkg.version)
    base = CACHE / "sources" / pkg.name / identity
    leaf = pkg.name if pkg.git_url else archive_dir(pkg.archive_name)
    src = Path(external).resolve(strict=True) if external else base / leaf
    # 显式指定缓存路径时，也要与自动获取该工作树的任务互斥。
    path = lock_path(src)
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if external and pkg.name != "v8":
            yield src, ""
        else:
            if not external:
                base.mkdir(parents=True, exist_ok=True)
            engine.src_dir = base
            yield engine.fetch_source(pkg)


def revision(src, env):
    if not (src / ".git").exists():
        return "", None
    def git(*args):
        return subprocess.check_output(["git", "-C", src, *args], env=env, text=True).strip()
    return git("rev-parse", "HEAD"), bool(git("status", "--porcelain", "--untracked-files=normal"))


def build_area(base, name, identity, rebuild=False, default=None):
    """记录实际构建目录；强制重建时新建目录，保留旧目录与输入文件。"""
    marker = base / f".{name}-{identity}.current"
    if not rebuild and marker.exists():
        leaf = marker.read_text().strip()
        if not leaf.startswith(name + "-") or Path(leaf).name != leaf:
            raise ValueError(f"构建目录记录无效: {marker}")
        dest = base / leaf
        if dest.is_dir() and not dest.is_symlink():
            return dest
    if not rebuild and default:
        return base / default
    dest = Path(tempfile.mkdtemp(prefix=name + "-", dir=base))
    tmp = marker.with_suffix(".tmp")
    tmp.write_text(dest.name)
    os.replace(tmp, marker)
    return dest
