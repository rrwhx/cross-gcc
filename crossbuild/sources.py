"""不同工具链共用源码，单个源的更新与构建互斥。"""
from contextlib import contextmanager
from dataclasses import dataclass, replace
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import unquote, urlsplit
import zipfile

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


@dataclass(frozen=True)
class Source:
    kind: str
    location: str

    @property
    def local(self):
        return self.kind in ("directory", "archive", "file")

    @property
    def label(self):
        return self.location if self.local else display_url(self.location)


def display_url(url):
    if "://" not in url:
        return url
    parts = urlsplit(url)
    return parts._replace(netloc=parts.netloc.rsplit("@", 1)[-1], query="", fragment="").geturl()


def parse(raw, single_file=""):
    """判定用户指定的主源码，不展开归档，不访问远端。"""
    url = urlsplit(raw)
    if raw.startswith(("git+https://", "git+http://", "git+ssh://", "git+file://")):
        return Source("git", raw[4:])
    if raw.startswith(("git://", "ssh://", "git@")):
        return Source("git", raw)
    if url.scheme in ("http", "https", "ftp"):
        if not url.netloc:
            raise ValueError("源码 URL 缺少主机名")
        if url.path.rstrip("/").endswith(".git"):
            return Source("git", raw)
        kind, location, filename = "url", raw, unquote(url.path)
    else:
        if url.scheme == "file":
            if url.netloc not in ("", "localhost") or url.query or url.fragment:
                raise ValueError("file URL 只支持本地路径")
            raw = unquote(url.path)
        elif url.scheme:
            raise ValueError(f"不支持的源码协议: {url.scheme}")
        path = Path(raw).expanduser().resolve(strict=True)
        if path.is_dir():
            return Source("directory", str(path))
        if not path.is_file():
            raise ValueError(f"源码不是普通文件: {path}")
        kind, location, filename = "archive", str(path), path.name
    suffix = Path(filename).suffix
    if suffix in (".c", ".cc", ".cpp", ".cxx"):
        if not single_file or suffix != Path(single_file).suffix:
            raise ValueError("此配方不支持该单文件入口，请传源码目录或归档")
        kind = "file" if kind == "archive" else "file-url"
    return Source(kind, location)


def override(pkg, version, src, stem=None):
    if version and pkg.version_locked:
        raise ValueError(f"{pkg.name} 的版本与补丁固定，不能覆盖")
    if not src:
        return with_version(pkg, version, stem) if version else pkg
    if src.kind == "git":
        git = replace(pkg, git_url=src.location, archive_ext="", source_url="", archive_stem="")
        return with_version(git, version or "git")
    if version:
        if version == "git" or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._+-]*", version):
            raise ValueError(f"{pkg.name}: 本地目录或归档仅接受版本号，不执行 Git 切换")
        if stem:
            stem(version)
        pkg = replace(pkg, version=version)
    return pkg


def validate_paths(engine):
    """创建目录、锁和编译器入口之前检查所有外部路径，包括符号链接。"""
    external = getattr(engine.args, "sources", {})
    if not external:
        return
    paths = [engine.work_dir, engine.build_base, engine.log_dir, engine.install_dir,
             engine.download_dir, CACHE]
    if engine.args.manifest:
        paths.append(Path(engine.args.manifest))
    for src in external.values():
        if not src.local:
            continue
        for path in paths:
            if path and path.resolve().is_relative_to(Path(src.location)):
                raise ValueError(f"输出目录不能位于外部源码内: {path}")


def archive_dir(filename):
    for ext in (".tar.gz", ".tar.bz2", ".tar.xz", ".tgz", ".tar", ".zip"):
        if filename.endswith(ext):
            return filename[:-len(ext)]
    return filename.rsplit(".", 1)[0]


def lock_path(src):
    return CACHE / "locks" / (key(str(src.resolve())) + ".lock")


def unpack(archive, dest, single_file=""):
    """解压成功后再发布，兼容顶层目录改名和平铺的源码包。"""
    with tempfile.TemporaryDirectory(prefix=".extract.", dir=dest.parent) as tmp:
        root = Path(tmp) / "source"
        root.mkdir()
        if single_file:
            (root / single_file).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(archive, root / single_file)
        elif zipfile.is_zipfile(archive):
            with zipfile.ZipFile(archive) as z:
                for entry in z.infolist():
                    path = Path(z.extract(entry, root))
                    if not entry.is_dir() and entry.external_attr >> 16 & 0o111:
                        path.chmod(0o755)
        else:
            subprocess.run(["tar", "-xf", archive, "-C", root], check=True)
        children = list(root.iterdir())
        if not children:
            raise ValueError(f"空源码归档: {archive}")
        if not single_file and len(children) == 1 and children[0].is_dir() and not children[0].is_symlink():
            root = children[0]
        root.rename(dest)


def explicit_source(engine, pkg, source, dest):
    if dest.exists():
        return dest, source.label
    if source.local:
        archive = Path(source.location)
    else:
        # 仅自定义 URL 额外隔离同名文件；常规配方仍按原归档名缓存。
        name = Path(urlsplit(source.location).path).name
        if name in ("", ".", ".."):
            name = pkg.name + ".archive"
        archive = engine.download_dir / ".sources" / key(source.location) / name
        archive.parent.mkdir(parents=True, exist_ok=True)
        lib = Path(__file__).resolve().parents[1] / "lib.sh"
        cmd = ["bash", "-c", 'set -e; source "$1"; download "$2" "$3"',
               "fetch", lib, source.location, archive]
        result = subprocess.run(cmd, env=engine.env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        print(result.stdout.replace(source.location, source.label), file=sys.stderr, end="")
        if result.returncode:
            raise RuntimeError(f"下载失败: {source.label}")
    entry = pkg.single_file if source.kind in ("file", "file-url") else ""
    unpack(archive, dest, entry)
    return dest, source.label


@contextmanager
def checkout(engine, pkg):
    source = engine.args.sources.get(pkg.name)
    group = getattr(pkg, "source_group", "") or pkg.name
    if source and source.kind == "directory":
        src = Path(source.location)
    elif source and source.kind != "git":
        # 显式本地文件按实际输入区分，替换同名归档后重新解压。
        stamp = None
        if source.local:
            st = Path(source.location).stat()
            stamp = (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns)
        src = CACHE / "sources" / pkg.name / key(source.kind, source.location, stamp) / "source"
    else:
        identity = key(pkg.git_url, pkg.git_ref, pkg.git_recursive, pkg.source_url,
                       pkg.archive_name, "" if pkg.git_url and group != pkg.name else pkg.version)
        src = CACHE / "sources" / group / identity / (group if pkg.git_url else archive_dir(pkg.archive_name))
    path = lock_path(src)
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        engine.src_dir = src.parent
        if not (source and source.kind == "directory"):
            engine.src_dir.mkdir(parents=True, exist_ok=True)
        if source and source.kind == "directory" and pkg.name != "v8":
            yield src, source.label
        elif source and source.kind not in ("directory", "git"):
            yield explicit_source(engine, pkg, source, src)
        else:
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
