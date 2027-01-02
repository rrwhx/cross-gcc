#!/usr/bin/env python3
"""下载本仓库当前滚动发布的附件。"""
import argparse
from contextlib import ExitStack
import fnmatch
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile
import textwrap
from urllib.error import HTTPError

REPO = os.environ.get("GITHUB_REPOSITORY", "rrwhx/cross-gcc")
API = f"https://api.github.com/repos/{REPO}/releases"
BENCHMARK_FILE = Path(__file__).resolve().parent / "crossbuild/benchmarks.txt"
COMMON = ("riscv64", "aarch64", "x86_64")
TARGETS = (*COMMON, "i686", "loongarch64")
ARCHES = (*TARGETS, "riscv32")
SCRIPT_PROJECTS = ("octane", "node-benchmark", "jetstream3", "pybench", "pyperformance")
ALIASES = {"amd64": "x86_64", "arm64": "aarch64", "rv64": "riscv64", "rv32": "riscv32"}


def files(pattern, arches=TARGETS):
    return {pattern.format(arch): arch for arch in arches}


# 当前工作流维护的滚动标签。帮助和筛选共用同一份包名、文件名与架构表。
RELEASES = {
    "latest-programs": {
        "tools": files("tools-{}-linux-gnu.tar.gz"),
        "libs": files("libs-{}-linux-gnu.tar.gz"),
        "python": files("python-{}-linux-gnu.tar.gz"),
        "python-dynamic": files("python-dynamic-{}-linux-gnu.tar.gz"),
        "js": files("js-{}-linux-gnu.tar.gz", (*COMMON, "loongarch64")),
        "benchmarks": files("benchmarks-{}-linux-gnu.tar.gz", COMMON),
        "benchmarks-scripts": {"benchmarks-scripts.tar.gz": None},
    },
    "latest-toolchain": {
        "cross": {
            **files("cross-{}-linux-gnu.tar.xz", ARCHES),
            "cross-riscv64-linux-musl.tar.xz": "riscv64",
            "cross-riscv64-unknown-elf.tar.xz": "riscv64",
        },
    },
    "latest-qemu": {"qemu": files("qemu-linux-{}.tar.xz", COMMON)},
    "latest-images": {
        "linux-image": files("linux-{}-image.tar.gz"),
        "linux-headers": files("linux-{}-headers.tar.gz"),
        "linux-modules": files("linux-{}-modules.tar.gz"),
    },
    "latest-mini-kernels": {"linux-image-min": files("linux-{}-image-min.tar.gz")},
}


def catalog(projects):
    """离线列出可用选项。下载时按线上清单确认附件。"""
    yield "滚动发布标签与包名（--release / --package）"
    for tag, packages in RELEASES.items():
        yield f"  {tag:<22} {', '.join(packages)}"
    yield ""
    yield "脚本测试（-p 选择任一名称均下载同一个架构无关包，复用 Python 或 JS 运行时）"
    yield "  " + ", ".join(SCRIPT_PROJECTS)
    yield ""
    yield "原生测试项目（--package 可直接使用下列名称）"
    if projects:
        yield textwrap.fill(", ".join(projects), width=78, initial_indent="  ", subsequent_indent="  ",
                            break_on_hyphens=False)
    else:
        yield "  未找到 crossbuild/benchmarks.txt。请保留该清单以便按项目选择。"
    yield "  -p benchmarks 下载整个 .tar.gz。选择单项需保留 crossbuild/benchmarks.txt。"
    yield "  例如 -p multiload -a rv64 先缓存 benchmarks-riscv64-linux-gnu.tar.gz，"
    yield "  再生成 multiload-riscv64-linux-gnu.tar.gz，保留 programs-<target>/benchmarks/multiload/。"
    yield "  一次选择多个测试项目时，每个架构的合集只下载一次。"
    yield ""
    yield "附件文件名（--file，按仓库发布规则列出，线上实际清单请用 --list）"
    yield "  每组另有 SHA256SUMS.txt 和 VERSIONS.txt，可以单独选择。"
    for tag, packages in RELEASES.items():
        yield f"  {tag}"
        for package, names in packages.items():
            yield textwrap.fill("  ".join(names), width=80, initial_indent=f"    {package:<17}",
                                subsequent_indent=" " * 21, break_long_words=False, break_on_hyphens=False)


def arguments(projects):
    p = argparse.ArgumentParser(
        description=f"""下载 {REPO} 的公开 GitHub Release 附件。
默认下载以下五个滚动 Release 的全部已上传附件，包括版本和校验清单。
不下载历史 Release 或 GitHub 自动生成的源码快照。
建议先用 --list 查看下载范围。需要 Python 3.9+ 和 curl，支持 curl 的代理环境变量。""",
        add_help=False, formatter_class=argparse.RawTextHelpFormatter, allow_abbrev=False,
        epilog="""筛选规则
  -r、-a、-p、-f 可重复或用逗号分隔，满足任意一个值即可。不同选项须同时满足。
  -r、-p、-f 区分大小写，支持 *、? 和 [abc] 通配符，请给模式加引号。
  -a 按架构精确匹配，排除无架构的清单文件。QEMU 按宿主架构筛选。
  -p 与 -f 互斥。-f 只匹配外层附件名，选择合集内的项目请用 -p。

常用命令
  ./download-releases.py --list
  ./download-releases.py -r latest-qemu --check-dir ./release
  ./download-releases.py
  ./download-releases.py -r latest-programs
  ./download-releases.py -r latest-programs -p tools,libs -a rv64
  ./download-releases.py -r latest-programs -p js,octane -a x86_64
  ./download-releases.py -r latest-programs -p python,pybench -a aarch64
  ./download-releases.py -r latest-programs -p python-dynamic -a rv64
  ./download-releases.py -r latest-programs -a rv64 -p multiload,core-to-core
  ./download-releases.py -r latest-toolchain -f cross-riscv64-unknown-elf.tar.xz
  ./download-releases.py -a riscv64
  ./download-releases.py -a arm64,amd64 -f '*-headers.tar.gz'
  ./download-releases.py -r latest-qemu,latest-toolchain -o ~/archives
  ./download-releases.py -r latest-programs -p 'python*' -a rv64 --list

""" + "\n".join(catalog(projects)) + """

保存与校验
  写入 <输出目录>/<Release 标签>/。按文件大小和 GitHub SHA256 复用已有文件。
  GitHub 未提供摘要时会提示并只校验大小。原生测试单项另按项目内的 SHA256SUMS.txt 校验。
  API 限流时改读各组公开的 SHA256SUMS.txt，此时只列清单中的文件，大小可能未知。
  暂未发布的组会跳过。
  校验通过后原子替换，失败保留旧文件，继续下载其他附件。
  退出码 0 表示成功，1 表示查询或下载失败，2 表示参数错误或无匹配。""")
    opts = p.add_argument_group("选项")
    opts.add_argument("-h", "--help", action="help", help="显示全部选项、包名、架构、文件名和示例")
    opts.add_argument("-r", "--release", action="append", metavar="TAG", help="滚动 Release 标签，默认全部五组")
    opts.add_argument("-a", "--arch", action="append", metavar="ARCH",
                      help="可识别的架构（默认不限）\n" + ", ".join(ARCHES)
                           + "\n可用别名\n" + "  ".join(f"{k}={v}" for k, v in ALIASES.items()))
    group = opts.add_mutually_exclusive_group()
    group.add_argument("-p", "--package", action="append", metavar="NAME", help="逻辑包名或测试项目名，见下方目录")
    group.add_argument("-f", "--file", action="append", metavar="FILE", help="GitHub 附件文件名或通配模式")
    opts.add_argument("-o", "--output-dir", type=Path, default=Path("downloads/releases"), metavar="DIR",
                      help="输出目录，默认 ./downloads/releases")
    opts.add_argument("-l", "--list", "--dry-run", action="store_true", help="在线列出匹配附件及可用的大小信息，不写文件")
    opts.add_argument("--force", action="store_true", help="重新下载并校验，即使本地已有相同文件")
    opts.add_argument("--check-dir", type=Path, metavar="DIR",
                      help="离线核对单个标签的完整附件名，需指定 -r TAG，不下载文件")
    args = p.parse_args()
    for key in ("release", "arch", "package", "file"):
        items = getattr(args, key)
        if items is not None:
            values = [v.strip() for item in items for v in item.split(",")]
            if not all(values):
                p.error(f"--{key} 不能包含空值")
            setattr(args, key, values)
    if args.check_dir is not None:
        if not args.release or len(args.release) != 1 or args.release[0] not in RELEASES:
            p.error("--check-dir 需要用 -r 指定一个完整的发布标签")
        if args.arch or args.package or args.file or args.list or args.force:
            p.error("--check-dir 不能与筛选、列出或强制下载选项同时使用")
    if args.arch:
        args.arch = {ALIASES.get(x, x) for x in args.arch}
        if args.arch - set(ARCHES):
            p.error("未知架构 " + ", ".join(sorted(args.arch - set(ARCHES))))
    args.release = [tag for tag in RELEASES if matches(tag, args.release)]
    if not args.release:
        p.error("没有匹配的滚动标签，可选 " + ", ".join(RELEASES))
    args.projects = []
    if args.package:
        if any(matches(project, args.package) for project in SCRIPT_PROJECTS):
            args.package.append("benchmarks-scripts")
        args.projects = [name for name in projects if matches(name, args.package)]
        args.release = [
            tag for tag in args.release
            if any(matches(name, args.package) for name in RELEASES[tag])
            or (tag == "latest-programs" and args.projects)
        ]
        if not args.release:
            p.error("没有匹配的包或测试项目，请用 --help 查看完整列表")
    return args


def curl(url, *options):
    response = subprocess.check_output([
        "curl", "-sSL", "--retry", "3", "--connect-timeout", "20",
        "--speed-limit", "1024", "--speed-time", "60", "-w", "\n%{http_code}",
        *options, "--", url,
    ])
    body, _, status = response.rpartition(b"\n")
    if status != b"200":
        raise HTTPError(url, int(status), url, None, None)
    return body


def checksums(data):
    hashes = {}
    for line in data.decode().splitlines():
        digest, name = line.split(maxsplit=1)
        if not re.fullmatch(r"[0-9a-f]{64}", digest):
            raise ValueError(f"SHA256SUMS.txt 中的摘要无效: {name}")
        hashes[name] = digest
    return hashes


def from_manifests(tags):
    """匿名 API 限流时，直接读取发布工作流生成的公开清单。"""
    for tag in tags:
        base = f"https://github.com/{REPO}/releases/download/{tag}"
        try:
            data = curl(f"{base}/SHA256SUMS.txt")
        except HTTPError as exc:
            if exc.code == 404:
                continue
            raise
        assets = [dict(name=name, state="uploaded", size=None, digest=digest,
                       browser_download_url=f"{base}/{name}") for name, digest in checksums(data).items()]
        assets.append(dict(name="SHA256SUMS.txt", state="uploaded", size=len(data),
                           digest=hashlib.sha256(data).hexdigest(), content=data))
        yield {"tag_name": tag, "assets": assets}


def releases(tags):
    pending = list(tags)
    page = 1
    while True:
        try:
            batch = json.loads(curl(f"{API}?per_page=100&page={page}"))
        except HTTPError as exc:
            if exc.code not in (403, 429):
                raise
            print(f"[提示] GitHub API 返回 {exc.code}，改用公开发布清单", file=sys.stderr)
            yield from from_manifests(pending)
            return
        for release in batch:
            if not release["draft"] and release["tag_name"] in pending:
                pending.remove(release["tag_name"])
                yield release
        if not pending or len(batch) < 100:
            return
        page += 1


def matches(value, patterns):
    return not patterns or any(fnmatch.fnmatchcase(value, pattern) for pattern in patterns)


def select(items, args):
    for release in items:
        tag = release["tag_name"]
        packages = {name: (pkg, arch) for pkg, group in RELEASES[tag].items()
                    for name, arch in group.items()}
        for asset in release["assets"]:
            name = asset["name"]
            if asset["state"] != "uploaded" or not matches(name, args.file):
                continue
            package, arch = packages.get(name, ("", ""))
            # 一个脚本包供所有架构使用，显式选择时允许与带架构的运行时一起下载。
            if args.arch and arch not in args.arch:
                if package != "benchmarks-scripts" or not (args.package or args.file):
                    continue
            members = []
            if package == "benchmarks":
                members = [f"{p}-{arch}-linux-gnu.tar.gz" for p in args.projects]
            if not args.package or (package and matches(package, args.package)) or members:
                yield tag, asset, members


def stream_sha256(stream):
    h = hashlib.sha256()
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        h.update(block)
    return h.hexdigest()


def sha256(path):
    with path.open("rb") as stream:
        return stream_sha256(stream)


def save(path, size, digest, force, write):
    if not digest:
        print(f"[警告] {path} 没有 SHA256，仅校验大小", file=sys.stderr)

    def valid(file):
        return (file.is_file() and (size is None or file.stat().st_size == size)
                and (not digest or sha256(file) == digest))

    if not force and valid(path):
        print("[已校验]", path)
        return
    print("[写入]", path, flush=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        part = Path(tmp) / "download"
        write(part)
        if not valid(part):
            raise ValueError(f"{path} 文件大小或 SHA256 不符")
        os.replace(part, path)


def verify_project(path, prefix):
    """对重新生成的单项包核对普通文件清单和运行入口。"""
    actual = {}
    expected = None
    with tarfile.open(path, "r|gz") as archive:
        for item in archive:
            if not item.isfile():
                continue
            name = item.name.removeprefix(prefix + "/")
            with archive.extractfile(item) as src:
                if name == "SHA256SUMS.txt":
                    expected = checksums(src.read())
                else:
                    actual["./" + name] = stream_sha256(src)
    if "./run.sh" not in actual or expected != actual:
        raise ValueError(f"{prefix} 文件缺失或 SHA256 不符")


def split_benchmarks(path, members, force):
    # 用一次顺序读取分发所有选中的项目，保留与整包相同的路径和执行权限。
    target = path.name.removeprefix("benchmarks-").removesuffix(".tar.gz")
    base = f"programs-{target}/benchmarks/"
    selected = {name.removesuffix(f"-{target}.tar.gz"): name for name in members}
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        with ExitStack() as stack:
            outputs = {}
            for project, name in selected.items():
                # 固定 gzip 头，重复选择相同项目时可逐字节复用。
                gz = stack.enter_context(gzip.GzipFile(str(Path(tmp) / name), "wb", mtime=0))
                outputs[project] = stack.enter_context(tarfile.open(fileobj=gz, mode="w|"))
            with tarfile.open(path, "r|gz") as archive:
                for item in archive:
                    if not item.name.startswith(base):
                        continue
                    project = item.name[len(base):].partition("/")[0]
                    if project not in outputs:
                        continue
                    if ".." in Path(item.name).parts or not (item.isfile() or item.isdir() or item.issym()):
                        raise ValueError(f"无效的测试文件: {item.name}")
                    if item.issym() and (item.linkname.startswith("/") or ".." in Path(item.linkname).parts):
                        raise ValueError(f"无效的测试链接: {item.name}")
                    if item.isfile():
                        with archive.extractfile(item) as src:
                            outputs[project].addfile(item, src)
                    else:
                        outputs[project].addfile(item)
        for project, name in selected.items():
            part = Path(tmp) / name
            verify_project(part, base + project)
            dest = path.parent / name
            if not force and dest.is_file() and sha256(dest) == sha256(part):
                print("[已校验]", dest)
                continue
            os.replace(part, dest)
            print("[写入]", dest)


def download(tag, asset, members, args):
    if any(s in ("", ".", "..") or "/" in s or "\\" in s for s in (tag, asset["name"], *members)):
        raise ValueError("标签或文件名不是单层路径")
    folder = args.output_dir.expanduser() / tag
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / asset["name"]
    digest = (asset.get("digest") or "").removeprefix("sha256:")

    def fetch(tmp):
        if "content" in asset:
            tmp.write_bytes(asset["content"])
        else:
            curl(asset["browser_download_url"], "-o", str(tmp))

    save(path, asset["size"], digest, args.force, fetch)
    if members:
        split_benchmarks(path, members, args.force)


def size_text(size):
    if size is None:
        return "-"
    if size < 1024:
        return f"{size} B"
    if size < 1048576:
        return f"{size / 1024:.2f} KiB"
    return f"{size / 1048576:.2f} MiB"


def check_inventory(tag, folder):
    """用下载脚本的包名表检查实际产物，避免 CI 漏包后误删已有附件。"""
    expected = {"VERSIONS.txt", "SHA256SUMS.txt"}
    for names in RELEASES[tag].values():
        expected.update(names)
    actual = {path.name for path in folder.iterdir() if path.is_file()}
    for name in sorted(expected - actual):
        print(f"[缺少] {tag}/{name}", file=sys.stderr)
    for name in sorted(actual - expected):
        print(f"[多余] {tag}/{name}", file=sys.stderr)
    return int(actual != expected)


def main():
    projects = BENCHMARK_FILE.read_text(encoding="utf-8").split() if BENCHMARK_FILE.is_file() else []
    args = arguments(projects)
    try:
        if args.check_dir is not None:
            return check_inventory(args.release[0], args.check_dir)
        items = list(releases(args.release))
        plan = list(select(items, args))
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError) as exc:
        print("无法读取发布文件列表", exc, file=sys.stderr)
        return 1
    available = {item["tag_name"] for item in items}
    for tag in args.release:
        if tag not in available:
            print(f"[跳过] {tag} 尚未发布或发布清单暂不可用", file=sys.stderr)
    if not available:
        return 2
    if not plan:
        print("没有匹配的附件，请检查 --release、--arch、--package 或 --file", file=sys.stderr)
        return 2
    sizes = [asset["size"] for _, asset, _ in plan]
    total = "清单未提供文件大小" if None in sizes else "合计 " + size_text(sum(sizes))
    print(f"匹配 {len(plan)} 个附件，{total}")
    failed = 0
    for tag, asset, members in plan:
        if args.list:
            print(f"{size_text(asset['size']):>13}  {tag}/{asset['name']}")
            for member in members:
                print(f"                -> {member}")
            continue
        try:
            download(tag, asset, members, args)
        except (OSError, EOFError, ValueError, KeyError, tarfile.TarError, subprocess.CalledProcessError) as exc:
            print(f"[失败] {tag}/{asset['name']} {exc}", file=sys.stderr)
            failed += 1
    return int(bool(failed))


if __name__ == "__main__":
    sys.exit(main())
