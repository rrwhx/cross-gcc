#!/usr/bin/env python3
"""
crossbuild/build.py — 跨平台构建系统

声明式包定义 + 命令式构建后端，支持库/可执行程序的交叉编译与本地编译。
静态/动态链接为一等公民。产物包含源码位置、执行命令、版本等完整元数据。

用法:
  ./crossbuild/build.py --list
  ./crossbuild/build.py mbw coremark
  ./crossbuild/build.py zlib@1.3.1 zstd --toolchain ./cross-aarch64-linux-gnu
  ./crossbuild/build.py pigz=./pigz --version zlib=1.3.1
"""

import argparse
from copy import deepcopy
from contextlib import ExitStack
import fcntl
import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
import textwrap
import time
from dataclasses import dataclass, field, asdict
from pathlib import Path
from typing import Optional
import runpy

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))
import artifacts
import toolchain
import sources
import replay
import plan

# ============================================================================
# 构建结果 / 元数据
# ============================================================================

@dataclass
class BuildResult:
    package: str
    version: str
    target: str
    link_type: str  # static | shared | static-libs
    source_dir: str
    build_dir: str
    install_dir: str
    inputs: dict = field(default_factory=dict)   # 源码 URL / ref / 编译器 / 依赖
    commands: list = field(default_factory=list)
    outputs: list = field(default_factory=list)  # [{path, size, sha256}]
    duration_seconds: float = 0.0
    success: bool = False
    error: str = ""


# ============================================================================
# 包定义 — 声明式 + 钩子
# ============================================================================

@dataclass
class PackageDef:
    """声明式包定义"""
    name: str
    version: str
    description: str = ""
    # 阶段命令与源码获取
    source_url: str = ""          # 自定义下载地址
    archive_ext: str = ""         # 内置镜像组的归档后缀
    archive_stem: str = ""        # 不含后缀的归档名，可用 {ver}，默认为“包名-版本”
    git_url: str = ""             # git clone
    git_ref: str = ""             # branch/tag/完整提交 SHA，空值表示远端 HEAD
    git_recursive: bool = False
    # 构建系统
    build_system: str = ""        # autotools | cmake | make | meson | custom
    # 源码内的子目录 (cmake source path 等)
    source_subdir: str = ""
    # 选择源码与目标时即可判断的约束。
    source_group: str = ""
    single_file: str = ""
    version_locked: bool = False
    arches: tuple = ()
    linux_only: bool = False
    glibc_only: bool = False
    job_memory_mb: int = 0
    note: str = ""
    products: tuple = ()  # 上游安装的常用产物，供 --info 查询
    # 静态/动态支持
    supports_static: bool = True
    supports_shared: bool = True
    supports_static_libs: bool = False
    # 类型
    program: str = ""  # 安装后必须提供的目标程序
    pkg_type: str = "library"     # library | executable | framework
    # 依赖 (其他包名)
    dependencies: list = field(default_factory=list)
    # 构建参数 (通用)
    configure_args: list = field(default_factory=list)
    cmake_args: list = field(default_factory=list)
    make_args: list = field(default_factory=list)
    env_extra: dict = field(default_factory=dict)
    # 链接方式参数: 引擎默认注入 static/shared 标志; 置 link_args_auto=False 可完全接管
    # (zlib 等手写 configure 不认 --disable-shared, 需用 static_args 显式覆盖)
    # static_args/shared_args 语义: 追加到该后端的主配置命令
    # (cmake/autotools/meson → configure阶段; make → build 阶段)
    link_args_auto: bool = True
    static_args: list = field(default_factory=list)
    shared_args: list = field(default_factory=list)
    # 需走环境变量而非 argv 的链接标志 (跨所有阶段生效)
    # 例: {"LDFLAGS": "-static"} —— 许多 make 项目只认 env 不认命令行传参
    static_env: dict = field(default_factory=dict)
    shared_env: dict = field(default_factory=dict)
    # 是否强制最终可执行文件静态链接 (与"产出 .a 而非 .so"是两个独立含义)。
    # None = 按 pkg_type 推断; 同时产出库与 CLI 的包 (lz4/zstd 等) 应显式置 True
    static_link_exe: Optional[bool] = None

    # 是否需要在 configure 前运行 autoreconf -fi
    # (源码仓库里没有 configure 脚本, 只有 configure.ac)
    autoreconf: bool = False
    # ---- configure 方言 (手写 configure 的项目标志名各异, 不应为此写 custom_builder) ----
    # 模板可用占位符: {target} {cc} {cxx} {prefix}
    # host_arg: 交叉编译时声明目标三元组的写法; "" = 不传 (zlib/fio 等不认 --host)
    host_arg: str = "--host={target}"
    # cc_arg: 通过命令行而非 CC 环境变量指定编译器 (例: fio 的 --cc={cc})
    cc_arg: str = ""
    # cross_prefix_arg: 工具链前缀写法 (例: x264 的 --cross-prefix={target}-)
    cross_prefix_arg: str = ""
    # 项目是否有 make install 目标; 无则靠 install_files 手动安装
    has_install_target: bool = True
    # 构建后的附加 make 步骤 (在子目录内执行)。两类用途:
    #  - libtool 项目的静态重链: libtool 会吞掉 LDFLAGS=-static, 必须删掉已链
    #    产物并用它自己的 -all-static 重链 (file)
    #  - 主构建完成后再编 benchmark/工具子目标 (OpenBLAS)
    # 格式: [{"dir": 子目录, "target": make 目标, "args": [额外变量],
    #        "static_only": 仅静态时执行(默认 False),
    #        "rm_first": 先删除同名产物(默认 False, 重链场景必须为 True)}]
    post_build_steps: list = field(default_factory=list)
    # 声明式产物安装: {构建目录内相对路径: 安装根内绝对路径}
    # 给那些没有 install 目标的小项目用 (例: coremark)
    install_files: dict = field(default_factory=dict)
    # 自定义构建函数名 (注册到 CUSTOM_BUILDERS)
    custom_builder: str = ""
    copy_source: bool = False  # 自定义构建需要在源码副本中运行
    # build_system="script" 用: 项目自带的构建包装脚本 (在源码根执行)
    # 例: WebKit 的 ["Tools/Scripts/build-jsc", "--jsc-only"]
    # 不走 configure/make, 所以 static_args/shared_args 追加到它后面
    build_script: list = field(default_factory=list)
    # 安装前缀
    install_prefix: str = "/usr"
    # 是否属于默认发布集 (--release): 选几个典型且构建简单的包,
    # 供 CI 开箱即用地发布; 重型/依赖多的包保留为手动指定
    release_default: bool = False

    @property
    def needs_source_copy(self):
        return self.build_system == "script" or self.copy_source

    @property
    def default_linkage(self) -> str:
        return "static" if self.supports_static else "shared"

    def resolve_linkage(self, requested) -> str:
        mode = requested or self.default_linkage
        if mode == "static-libs" and not self.supports_static_libs:
            raise ValueError(f"{self.name}: 不支持 --static-libs")
        if mode == "shared" and not self.supports_shared:
            raise ValueError(f"{self.name}: 不支持动态构建")
        if mode != "shared" and not self.supports_static:
            raise ValueError(f"{self.name}: 不支持静态链接")
        return mode

    @property
    def archive_name(self) -> str:
        if self.archive_ext:
            stem = self.archive_stem.replace("{ver}", self.version) or f"{self.name}-{self.version}"
            return f"{stem}.{self.archive_ext}"
        return self.source_url.replace("{ver}", self.version).rsplit("/", 1)[-1]

    def archive_source(self, env, dest=None) -> str:
        """共用 Bash 镜像和下载逻辑。预览或命中缓存时只展开首选地址。"""
        group = self.name if self.archive_ext else "direct"
        path = self.archive_name if self.archive_ext else self.source_url.replace("{ver}", self.version)
        # 复用工具链的 GNU 镜像列表，主站连接超时时继续尝试同名归档。
        gnu = "https://ftp.gnu.org/gnu/"
        if group == "direct" and path.startswith(gnu):
            group, path = "gnu", path.removeprefix(gnu)
        cmd = ["bash", "-c", r"""
            set -euo pipefail
            source "$1"
            status=0
            if [[ -n "$4" ]]; then download_mirrored "$2" "$3" "$4" || status=$?; fi
            printf '%s\n' "${CN:-}"
            (( status == 0 )) || exit "$status"
            if [[ -n "${DOWNLOAD_URL:-}" ]]; then
                printf '%s\n' "$DOWNLOAD_URL"
            else
                get_mirrors "$2" "$3" urls
                resolve_download_url "${urls[0]}"
            fi
        """, "archive-source", str(ROOT.parent / "lib.sh"),
               group, path, str(dest or "")]
        # 即使首个包下载失败，也将探测结果传给后续包。
        result = subprocess.run(cmd, env=env, stdout=subprocess.PIPE, text=True)
        cn, _, url = result.stdout.partition("\n")
        if cn in ("0", "1"):
            env["CN"] = cn
        if result.returncode or not url.strip():
            raise RuntimeError(f"获取源码地址或下载失败: {self.name}")
        return url.strip()


# ---------------------------------------------------------------------------
# 包注册表
# ---------------------------------------------------------------------------
PACKAGES: dict[str, PackageDef] = {}


def register(pkg: PackageDef):
    if not pkg.name or not all(c.isalnum() or c in "-_+." for c in pkg.name) or pkg.name.startswith("."):
        raise ValueError(f"包名无效: {pkg.name}")
    if pkg.source_group and (pkg.source_group.startswith(".") or "/" in pkg.source_group):
        raise ValueError(f"源码组名无效: {pkg.source_group}")
    if pkg.single_file and (Path(pkg.single_file).is_absolute() or ".." in Path(pkg.single_file).parts):
        raise ValueError(f"单文件入口必须使用源码内的相对路径: {pkg.single_file}")
    PACKAGES[pkg.name] = pkg
    return pkg


def load_recipes(path: Path):
    """从 JSON 加载包定义 (配置式层): 新增或覆盖内置包

    格式: {"packages": [{"name": "foo", "version": "1.0", ...}, ...]}
    字段名与 PackageDef 一致; 未知字段直接报错, 避免静默失效。
    """
    if not path.is_file():
        error(f"recipes 文件不存在: {path}")
        sys.exit(1)
    try:
        data = json.loads(path.read_text())
    except json.JSONDecodeError as e:
        error(f"recipes JSON 解析失败 ({path}): {e}")
        sys.exit(1)

    valid = {f.name for f in PackageDef.__dataclass_fields__.values()}
    for entry in data.get("packages", []):
        unknown = set(entry) - valid
        if unknown:
            error(f"recipes {path}: 包 '{entry.get('name', '?')}' 含未知字段 {sorted(unknown)}")
            sys.exit(1)
        if "name" not in entry:
            error(f"recipes {path}: 包定义缺少 name 字段")
            sys.exit(1)
        register(PackageDef(**entry))
        info(f"已加载包定义: {entry['name']} (来自 {path})")


# ============================================================================
# 工具函数
# ============================================================================

class Colors:
    RESET = "\033[0m"
    RED = "\033[0;31m"
    GREEN = "\033[0;32m"
    CYAN = "\033[0;36m"
    YELLOW = "\033[0;33m"
    BOLD = "\033[1m"


def info(msg):
    print(f"{Colors.CYAN}[INFO]{Colors.RESET} {msg}")


def step(msg):
    print(f"{Colors.GREEN}[STEP]{Colors.RESET} {msg}")


def error(msg):
    print(f"{Colors.RED}[ERROR]{Colors.RESET} {msg}", file=sys.stderr)


def ok(msg):
    print(f"{Colors.GREEN}[OK]{Colors.RESET} {msg}")


def run_cmd(cmd, cwd=None, env=None, log_file=None, *, verbose=False, announced=False):
    """保留阶段日志；详细模式将同一输出流同时转发到终端。"""
    cmd = list(map(str, cmd))
    prefix = f"cd {shlex.quote(str(cwd))} && " if cwd else ""
    if not announced:
        info(f"  $ {prefix}{shlex.join(cmd)}")
    sys.stdout.flush()
    if not log_file:
        return subprocess.run(cmd, cwd=cwd, env=env)

    log_file.parent.mkdir(parents=True, exist_ok=True)
    with log_file.open("wb") as log:
        log.write(f"$ {prefix}{shlex.join(cmd)}\n".encode())
        log.flush()
        if verbose:
            with subprocess.Popen(cmd, cwd=cwd, env=env, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT) as proc:
                while chunk := proc.stdout.read1(65536):
                    log.write(chunk)
                    sys.stdout.buffer.write(chunk)
                    sys.stdout.buffer.flush()
                result = subprocess.CompletedProcess(cmd, proc.wait())
        else:
            result = subprocess.run(cmd, cwd=cwd, env=env, stdout=log, stderr=subprocess.STDOUT)
    if result.returncode:
        error(f"命令失败 (exit {result.returncode})，日志: {log_file}")
        if not verbose:
            from collections import deque
            with log_file.open(errors="replace") as log:
                for line in deque(log, maxlen=30):
                    print("    " + line.rstrip(), file=sys.stderr)
    return result


# ============================================================================
# 构建引擎
# ============================================================================

def cmake_environment(env):
    """构建目录和配置标记使用同一组影响 CMake 配置的环境变量。"""
    return {k: env.get(k) for k in (
        "CC", "CXX", "CFLAGS", "CXXFLAGS", "CPPFLAGS", "LDFLAGS",
        "CMAKE_PREFIX_PATH", "CMAKE_TOOLCHAIN_FILE", "CMAKE_GENERATOR")}


class BuildEngine:
    """构建引擎：管理源码获取、编译、安装"""

    def __init__(self, args):
        self.args = args
        self.recorder = None
        self.verbose = getattr(args, "verbose", False)
        self.target = args.target
        self.native = args.native
        self.static = args.static
        self.install = not args.no_install
        self.jobs = args.jobs or args.cpus
        self.work_dir = Path(args.work_dir).resolve()
        self.download_dir = (Path(args.download_dir).resolve() if args.download_dir
                             else sources.CACHE / "downloads")
        self.src_dir = sources.CACHE / "sources"
        self.build_base = (Path(args.build_dir).resolve() if args.build_dir
                           else self.work_dir / f"build-{self.target or 'native'}")
        self.log_dir = (Path(args.log_dir).resolve() if args.log_dir
                        else self.work_dir / f"logs-{self.target or 'native'}")
        self.install_dir = Path(args.install_dir).resolve() if args.install_dir else None

        # 编译器设置
        self.env = os.environ.copy()
        # 源码仓库独立于调用方的 Git 工作树、索引和对象目录。
        for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR",
                     "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES"):
            self.env.pop(name, None)
        if not self.native and self.target:
            toolchain_dir = Path(args.toolchain_dir).resolve() if args.toolchain_dir else None
            if toolchain_dir:
                self.env["PATH"] = f"{toolchain_dir / 'bin'}:{self.env['PATH']}"
            prefix = f"{self.target}-"
            self.env["CC"] = args.cc or f"{prefix}gcc"
            self.env["CXX"] = args.cxx or f"{prefix}g++"
            self.env["AR"] = f"{prefix}ar"
            self.env["RANLIB"] = f"{prefix}ranlib"
            self.env["STRIP"] = f"{prefix}strip"
            self.env["NM"] = f"{prefix}nm"
            self.sysroot = toolchain_dir / self.target if toolchain_dir else None
        else:
            self.env["CC"] = args.cc or "gcc"
            self.env["CXX"] = args.cxx or "g++"
            self.sysroot = None
        args.ranlib = self.env.get("RANLIB", "ranlib")

        sources.validate_paths(self)
        # 创建目录
        for d in [self.work_dir, self.download_dir, self.src_dir, self.build_base, self.log_dir]:
            d.mkdir(parents=True, exist_ok=True)

    # ------------------------------------------------------------------
    # 阶段命令与源码获取
    # ------------------------------------------------------------------

    def run(self, cmd, cwd=None, env=None, log_file=None):
        if self.verbose:
            if cmd[:2] == ["cmake", "--build"]:
                cmd = [*cmd, "--verbose"]
            elif cmd[0] == "make":
                cmd = [*cmd, "V=1", "VERBOSE=1"]
            elif str(cmd[0]).endswith("/ninja"):
                cmd = [*cmd, "-v"]
        if self.recorder:
            self.recorder.command(cmd, cwd, env)
            label = (log_file.name.removeprefix(self.recorder.result.package + "_") if log_file
                     else f"step-{len(self.recorder.result.commands)}.log")
            log_file = self.recorder.path.parent / label
        return run_cmd(cmd, cwd=cwd, env=env, log_file=log_file, verbose=self.verbose,
                       announced=self.recorder is not None)

    def fetch_source(self, pkg: PackageDef) -> tuple[Path, str]:
        """获取源码，返回源码目录和归档地址。Git 源码单独记录仓库与提交。"""
        if pkg.name in SOURCES:
            return SOURCES[pkg.name](self, pkg)
        if pkg.git_url:
            return self._git_clone(pkg), ""
        elif pkg.source_url or pkg.archive_ext:
            return self._download_tar(pkg)
        else:
            raise RuntimeError(f"{pkg.name}: 未指定源码来源")

    def _git_clone(self, pkg: PackageDef) -> Path:
        dest = self.src_dir / (pkg.source_group or pkg.name)
        # 与 Bash 构建脚本共用引用解析、缓存校验和更新逻辑；参数不插入 shell 文本。
        cmd = ["bash", "-c",
               'set -euo pipefail; source "$1"; git_clone "$2" "$3" "$4" "$5" "$6"',
               "git-source", str(ROOT.parent / "lib.sh"),
               pkg.git_url, str(dest), "1", pkg.git_ref,
               str(pkg.git_recursive).lower()]
        step(f"获取 Git 源码 {pkg.name} ({pkg.git_ref or 'HEAD'})")
        # 自定义地址可能带查询参数，日志与清单只记录公开地址。
        log = self.log_dir / f"{pkg.name}_clone.log"
        if sources.display_url(pkg.git_url) == pkg.git_url:
            r = run_cmd(cmd, env=self.env, log_file=log, verbose=self.verbose)
        else:
            r = subprocess.run(cmd, env=self.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            log.write_text(r.stdout.replace(pkg.git_url, sources.display_url(pkg.git_url)))
        if r.returncode != 0:
            raise RuntimeError(f"获取 Git 源码失败: {pkg.name}")
        # 公共工作树不能将本地修改悄悄带入其它工具链的构建。
        if sources.revision(dest, self.env)[1]:
            raise RuntimeError(f"共享 Git 缓存存在修改，请用 --src 指定本地源码: {dest}")
        return dest

    def _download_tar(self, pkg: PackageDef) -> tuple[Path, str]:
        fname = pkg.archive_name
        archive = self.download_dir / fname
        dirname = sources.archive_dir(fname)
        src_path = self.src_dir / dirname

        if src_path.exists():
            info(f"源码已存在: {src_path}")
            return src_path, pkg.archive_source(self.env)

        url = pkg.archive_source(self.env, archive)
        # 先解压到临时目录，成功后再发布，避免复用失败留下的半成品。
        step(f"解压 {fname}")
        sources.unpack(archive, src_path)
        return src_path, url

    # ------------------------------------------------------------------
    # 构建后端
    # ------------------------------------------------------------------

    def build_package(self, pkg: PackageDef, previous) -> BuildResult:
        """构建单个包"""
        t0 = time.time()
        resources = ExitStack()
        result = BuildResult(
            package=pkg.name,
            version=pkg.version,
            target=self.target or "native",
            link_type=self.args.linkage,
            source_dir="",
            build_dir="",
            install_dir="",
        )

        self.recorder = replay.Recorder(self.log_dir, result)
        result.inputs["reproduce"] = str(self.recorder.path)
        try:
            # 只向配方传递本次成功构建的依赖，避免链接旧安装树中残留的库。
            self.args.dependency_dirs = {}
            for name in pkg.dependencies:
                if name not in previous or not previous[name].success:
                    raise RuntimeError(f"依赖包未构建成功: {name}")
                self.args.dependency_dirs[name] = previous[name].build_dir
            pkg = configured_package(pkg, self.args)
            if pkg.custom_builder and pkg.custom_builder not in CUSTOM_BUILDERS:
                raise RuntimeError(f"{pkg.name}: 未注册自定义构建函数 '{pkg.custom_builder}'")
            # 获取源码
            external = self.args.sources.get(pkg.name)
            if pkg.name in PREFETCH:
                PREFETCH[pkg.name](self, pkg)
            src_path, source_url = resources.enter_context(sources.checkout(self, pkg))
            commit, dirty = sources.revision(src_path, self.env)
            result.source_dir = str(src_path)

            # 输入元数据 (可复现构建所需的全部输入)
            result.inputs = {
                **self.options,
                **result.inputs,
                "source_url": source_url,
                "git_url": sources.display_url(pkg.git_url) if not external or external.kind == "git" else "",
                "git_ref": pkg.git_ref if not external or external.kind == "git" else "",
                "git_commit": commit,
                "source_dirty": dirty,
                "external_source": bool(external),
                "source_kind": external.kind if external else ("git" if pkg.git_url else "archive"),
                "selection": "direct" if pkg.name in self.args.direct else "dependency",
                "version_override": pkg.name in self.args.version_override,
                "build_system": pkg.custom_builder or pkg.build_system,
                "cc": self.env.get("CC", ""),
                "cxx": self.env.get("CXX", ""),
                "sysroot": str(self.sysroot) if self.sysroot else "",
                "jobs": self.jobs,
                "dependencies": list(pkg.dependencies),
                "install_prefix": pkg.install_prefix,
                "installed": self.install,
            }

            # 构建目录
            if pkg.build_system == "cmake":
                identity = sources.key(str(src_path), commit, self.options, asdict(pkg),
                                       cmake_environment(self._link_env(pkg)))
                build_dir = sources.build_area(self.build_base, pkg.name, identity, self.args.rebuild)
            else:
                build_dir = Path(tempfile.mkdtemp(prefix=pkg.name + "-", dir=self.build_base))
            output_root = build_dir
            if pkg.needs_source_copy:
                # 这些上游脚本写入源码树，只在任务副本中执行。
                src_path = shutil.copytree(src_path, build_dir / "source")
                output_root = src_path
            result.build_dir = str(build_dir)

            # 安装目录
            if self.install and self.install_dir:
                inst_dir = self.install_dir
            else:
                inst_dir = build_dir / "_install"
            inst_dir.mkdir(parents=True, exist_ok=True)
            result.install_dir = str(inst_dir)
            self.recorder.setup(pkg, Path(result.source_dir), build_dir, inst_dir, self.env)
            self.recorder.dependencies([previous[name] for name in pkg.dependencies], self.install)

            # 安装前快照: 用于事后判定本包新增了哪些文件
            # (多包共用 --install-dir 时避免产物归属错串)
            pre = artifacts.snapshot(inst_dir) if self.install else {}

            # 选择构建方法
            if pkg.custom_builder and pkg.custom_builder in CUSTOM_BUILDERS:
                CUSTOM_BUILDERS[pkg.custom_builder](self, pkg, src_path, build_dir, inst_dir, result)
            elif pkg.build_system == "cmake":
                self._build_cmake(pkg, src_path, build_dir, inst_dir, result)
            elif pkg.build_system == "autotools":
                self._build_autotools(pkg, src_path, build_dir, inst_dir, result)
            elif pkg.build_system == "make":
                self._build_make(pkg, src_path, build_dir, inst_dir, result)
            elif pkg.build_system == "meson":
                self._build_meson(pkg, src_path, build_dir, inst_dir, result)
            elif pkg.build_system == "script":
                self._build_script(pkg, src_path, build_dir, inst_dir, result)
            elif pkg.build_system == "custom":
                raise RuntimeError(f"{pkg.name}: custom 构建系统但无自定义构建函数")
            else:
                raise RuntimeError(f"{pkg.name}: 未知构建系统 '{pkg.build_system}'")

            result.outputs = artifacts.collect(self, pkg, output_root, inst_dir, pre)
            result.success = True
            ok(f"{pkg.name} {pkg.version} 构建完成 ({self.target or 'native'}, {self.args.linkage})")

        except Exception as e:
            result.error = str(e)
            error(f"{pkg.name} 构建异常: {e}")

        finally:
            resources.close()
            self.recorder.finish()
            self.recorder = None
            result.duration_seconds = round(time.time() - t0, 2)
        return result

    # ------------------------------------------------------------------
    # 链接方式辅助 (静态链接为一等公民)
    # ------------------------------------------------------------------

    def _want_static_exe(self, pkg: PackageDef) -> bool:
        """是否需要强制最终可执行文件静态链接

        “产出 .a 而非 .so”与“可执行文件不动态链 libc”是两个独立决定:
        前者由 BUILD_SHARED_LIBS/--disable-shared 控制, 后者必须显式 -static。
        """
        if not self.static:
            return False
        if getattr(self.args, "static_libs", False):
            return False
        if pkg.static_link_exe is not None:
            return pkg.static_link_exe
        return pkg.pkg_type in ("executable", "framework")

    def _link_env(self, pkg: PackageDef) -> dict:
        """将包级 static_env/shared_env 合入环境 (跨 configure/build/install 生效)"""
        extra = dict(pkg.env_extra)
        extra.update(pkg.static_env if self.static else pkg.shared_env)
        return dict(self.env, **{k: str(v) for k, v in extra.items()}) if extra else self.env

    def _render(self, tmpl: str, pkg: PackageDef) -> list:
        """渲染 configure 方言模板, 返回 argv 片段

        模板可展开为多个参数 (如 node 的
        "--cross-compiling --dest-cpu={arch}"), 故用 shlex 切词。
        """
        rendered = tmpl.format(target=self.target or "",
                               arch=(self.target or "").split("-")[0],
                               cc=self.env.get("CC", ""),
                               cxx=self.env.get("CXX", ""),
                               prefix=pkg.install_prefix)
        return shlex.split(rendered)

    def _run_post_build_steps(self, pkg: PackageDef, build_dir: Path, result):
        """执行 post_build_steps (静态重链 / benchmark 等子目标)"""
        for spec in pkg.post_build_steps:
            if spec.get("static_only") and not self.static:
                continue
            subdir = spec.get("dir", ".")
            target = spec["target"]
            produced = build_dir / subdir / target
            if spec.get("rm_first") and produced.exists():
                if self.recorder:
                    self.recorder.command(["rm", "-f", "--", produced], env=self.env)
                produced.unlink()
            cmd = ["make", target] + list(spec.get("args", []))
            r = self.run(cmd, cwd=build_dir / subdir, env=self._link_env(pkg),
                        log_file=self.log_dir / f"{pkg.name}_post_{target}.log")
            if r.returncode != 0:
                raise RuntimeError(f"构建后步骤失败: {subdir}/{target}")
            if spec.get("rm_first") and not produced.exists():
                raise RuntimeError(f"重链后产物缺失: {produced}")

    def _build_cmake(self, pkg, src_path, build_dir, inst_dir, result):
        cmake_src = src_path / pkg.source_subdir if pkg.source_subdir else src_path
        if pkg.name in getattr(self.args, "sources", {}) and not (cmake_src / "CMakeLists.txt").is_file():
            raise ValueError(f"未找到 CMake 项目入口: {cmake_src}/CMakeLists.txt")
        cmake_args = [
            "cmake", str(cmake_src),
            f"-DCMAKE_INSTALL_PREFIX={pkg.install_prefix}",
            "-DCMAKE_EXPORT_COMPILE_COMMANDS=ON",
        ]

        # 静态/动态 (一等公民): link_args_auto=False 时完全由包定义接管
        if pkg.link_args_auto:
            cmake_args += ["-DBUILD_SHARED_LIBS=" + ("OFF" if self.static else "ON")]
            if self._want_static_exe(pkg):
                cmake_args += ["-DCMAKE_EXE_LINKER_FLAGS=-static"]
        cmake_args += pkg.static_args if self.static else pkg.shared_args
        env = self._link_env(pkg)
        if pkg.dependencies:
            # 为依赖 CMake 包提供本次构建的安装树或构建树。
            prefixes = [inst_dir / "usr"] if self.install else self.args.dependency_dirs.values()
            cmake_args.append("-DCMAKE_PREFIX_PATH=" + ";".join(map(str, prefixes)))

        # 交叉编译
        if not self.native and self.target:
            target_cpu = self.target.split("-")[0]
            cmake_args += [
                "-DCMAKE_SYSTEM_NAME=Linux",
                f"-DCMAKE_SYSTEM_PROCESSOR={target_cpu}",
                f"-DCMAKE_C_COMPILER={self.env['CC']}",
                f"-DCMAKE_CXX_COMPILER={self.env['CXX']}",
            ]
            if self.sysroot:
                cmake_args += [
                    f"-DCMAKE_SYSROOT={self.sysroot}",
                    "-DCMAKE_FIND_ROOT_PATH=" + (f"{inst_dir};" if pkg.dependencies and self.install else "") + str(self.sysroot),
                    "-DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY",
                    "-DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY",
                    "-DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY",
                ]

        cmake_args += pkg.cmake_args
        # 相同配置直接交给 CMake 的依赖检查，避免上游重新生成头文件。
        stamp = build_dir / ".configured"
        signature = sources.key(cmake_args, cmake_environment(env))
        if not (stamp.exists() and stamp.read_text() == signature
                and (build_dir / "CMakeCache.txt").exists()):
            r = self.run(cmake_args, cwd=build_dir, env=env,
                        log_file=self.log_dir / f"{pkg.name}_configure.log")
            if r.returncode != 0:
                raise RuntimeError("cmake configure 失败")
            if (build_dir / "CMakeCache.txt").is_file():
                stamp.write_text(signature)
        else:
            if self.recorder:
                self.recorder.command(cmake_args, build_dir, env, replay_only=True)
            info(f"复用 CMake 配置: {build_dir}")

        # Build
        build_cmd = ["cmake", "--build", ".", f"-j{self.jobs}"]
        r = self.run(build_cmd, cwd=build_dir, env=env,
                    log_file=self.log_dir / f"{pkg.name}_build.log")
        if r.returncode != 0:
            raise RuntimeError("cmake build 失败")

        # Install (cmake --install 尊重 DESTDIR 环境变量, 与 autotools/make 语义一致)
        if self.install:
            install_cmd = ["cmake", "--install", "."]
            inst_env = dict(env, DESTDIR=str(inst_dir))
            r = self.run(install_cmd, cwd=build_dir, env=inst_env,
                        log_file=self.log_dir / f"{pkg.name}_install.log")
            if r.returncode != 0:
                raise RuntimeError("cmake install 失败")

        # 收集产物

    def _build_autotools(self, pkg, src_path, build_dir, inst_dir, result):
        """configure + make + make install

        兼容 autoconf 与手写 configure: 目标/编译器/静态标志的具体写法
        全部由包定义的 configure 方言字段描述, 无需为此写 custom_builder。
        """
        # 多数 configure 项目需在源码目录内构建
        shutil.copytree(src_path, build_dir, dirs_exist_ok=True)

        # 仓库只有 configure.ac 时先生成 configure
        if pkg.autoreconf:
            ar_cmd = ["autoreconf", "-fi"]
            r = self.run(ar_cmd, cwd=build_dir, env=self.env,
                        log_file=self.log_dir / f"{pkg.name}_autoreconf.log")
            if r.returncode != 0:
                raise RuntimeError("autoreconf -fi 失败 (需 autoconf/automake/libtool)")

        configure_args = ["./configure", f"--prefix={pkg.install_prefix}"]
        # 交叉编译相关方言 (空模板 = 该项目不认这个标志)
        if not self.native and self.target:
            for tmpl in (pkg.host_arg, pkg.cross_prefix_arg):
                if tmpl:
                    configure_args += self._render(tmpl, pkg)
        if pkg.cc_arg:
            configure_args += self._render(pkg.cc_arg, pkg)
        # 链接方式: link_args_auto=False 时完全由 static_args/shared_args 接管
        if pkg.link_args_auto:
            if self.static:
                configure_args += ["--enable-static", "--disable-shared"]
            else:
                configure_args += ["--enable-shared", "--disable-static"]
        configure_args += pkg.static_args if self.static else pkg.shared_args
        configure_args += pkg.configure_args

        # 可执行文件静态链接靠 LDFLAGS (configure 阶段就要就位, 否则链接检测会不一致)
        env = self._link_env(pkg)
        if self._want_static_exe(pkg):
            env = dict(env, LDFLAGS=(env.get("LDFLAGS", "") + " -static").strip())

        r = self.run(configure_args, cwd=build_dir, env=env,
                    log_file=self.log_dir / f"{pkg.name}_configure.log")
        if r.returncode != 0:
            raise RuntimeError("configure 失败")

        make_cmd = ["make", f"-j{self.jobs}"] + pkg.make_args
        r = self.run(make_cmd, cwd=build_dir, env=env,
                    log_file=self.log_dir / f"{pkg.name}_build.log")
        if r.returncode != 0:
            raise RuntimeError("make 失败")

        # 构建后附加步骤 (libtool 静态重链 / benchmark 等子目标)
        self._run_post_build_steps(pkg, build_dir, result)

        if self.install:
            if pkg.has_install_target:
                install_cmd = ["make", "install", f"DESTDIR={inst_dir}"]
                r = self.run(install_cmd, cwd=build_dir, env=env,
                            log_file=self.log_dir / f"{pkg.name}_install.log")
                if r.returncode != 0:
                    raise RuntimeError("make install 失败")
            artifacts.install_declared(self, pkg, build_dir, inst_dir)

    def _build_make(self, pkg, src_path, build_dir, inst_dir, result):
        shutil.copytree(src_path, build_dir, dirs_exist_ok=True)

        # 工具链与链接方式赋值: build 与 install 必须收到同一套。
        # lz4 的 install 目标会按变量重新判定该构建什么, 只给 build 传
        # BUILD_SHARED=no 时, install 阶段会去编译 .so (CI 实测: 报
        # "compiling dynamic library" 并因 -static 导致 crtbeginT.o 重定位冲突)
        assigns = [f"CC={self.env['CC']}", f"CXX={self.env['CXX']}",
                   f"AR={self.env.get('AR', 'ar')}",
                   f"PREFIX={pkg.install_prefix}"]
        if pkg.link_args_auto and self.static:
            assigns.append("BUILD_SHARED=no")
        assigns += pkg.static_args if self.static else pkg.shared_args

        env = self._link_env(pkg)
        make_cmd = ["make", f"-j{self.jobs}"] + assigns
        # BUILD_SHARED=no 只决定库形态, 不影响 libc 链接方式;
        # 同时产出 CLI 的包 (如 lz4) 需额外用 LDFLAGS 强制静态可执行文件。
        # 仅作为命令行赋值传入 (优先级高于 Makefile 内赋值), 不放进 env,
        # 避免项目内部链接 .so 时误用 -static
        if self._want_static_exe(pkg):
            ldflags = (env.get("LDFLAGS", "") + " -static").strip()
            make_cmd.append(f"LDFLAGS={ldflags}")
        make_cmd += pkg.make_args

        r = self.run(make_cmd, cwd=build_dir, env=env,
                    log_file=self.log_dir / f"{pkg.name}_build.log")
        if r.returncode != 0:
            raise RuntimeError("make 失败")

        # 构建后附加步骤 (例: OpenBLAS 主库建好后再编 benchmark/)
        self._run_post_build_steps(pkg, build_dir, result)

        if self.install:
            if pkg.has_install_target:
                # 同样的 assigns (含 BUILD_SHARED=no), 但不带 LDFLAGS=-static:
                # install 不应再编译东西, 带上只会在链 .so 时出错
                install_cmd = ["make", "install", f"DESTDIR={inst_dir}"] + assigns
                r = self.run(install_cmd, cwd=build_dir, env=env,
                            log_file=self.log_dir / f"{pkg.name}_install.log")
                if r.returncode != 0:
                    raise RuntimeError("make install 失败")
            artifacts.install_declared(self, pkg, build_dir, inst_dir)

    def _build_meson(self, pkg, src_path, build_dir, inst_dir, result):
        setup_cmd = ["meson", "setup", str(build_dir), str(src_path),
                     f"--prefix={pkg.install_prefix}"]
        if pkg.link_args_auto:
            setup_cmd.append("--default-library=" + ("static" if self.static else "shared"))
            # --default-library 只管库形态; 可执行文件静态链接需 c_link_args
            if self._want_static_exe(pkg):
                setup_cmd += ["-Dc_link_args=-static", "-Dcpp_link_args=-static"]
        setup_cmd += pkg.static_args if self.static else pkg.shared_args
        env = self._link_env(pkg)
        if not self.native and self.target:
            cpu = self.target.split("-")[0]
            cross = build_dir / "cross.ini"
            cross.write_text(
                f"[binaries]\nc = {env['CC']!r}\ncpp = {env['CXX']!r}\n"
                f"ar = {env['AR']!r}\nstrip = {env['STRIP']!r}\n"
                f"[host_machine]\nsystem = 'linux'\ncpu_family = {cpu!r}\n"
                f"cpu = {cpu!r}\nendian = 'little'\n")
            if self.recorder:
                self.recorder.write("printf '%s' " + self.recorder.quote(cross.read_text()) +
                                    " > " + self.recorder.quote(cross))
            setup_cmd.extend(["--cross-file", str(cross)])
        r = self.run(setup_cmd, env=env,
                    log_file=self.log_dir / f"{pkg.name}_setup.log")
        if r.returncode != 0:
            raise RuntimeError("meson setup 失败")

        compile_cmd = ["meson", "compile", "-C", str(build_dir), f"-j{self.jobs}"]
        r = self.run(compile_cmd, env=env,
                    log_file=self.log_dir / f"{pkg.name}_build.log")
        if r.returncode != 0:
            raise RuntimeError("meson compile 失败")

        if self.install:
            install_cmd = ["meson", "install", "-C", str(build_dir),
                           "--destdir", str(inst_dir)]
            r = self.run(install_cmd, env=env,
                        log_file=self.log_dir / f"{pkg.name}_install.log")
            if r.returncode != 0:
                raise RuntimeError("meson install 失败")

    def _build_script(self, pkg, src_path, build_dir, inst_dir, result):
        """项目自带构建包装脚本 (如 WebKit 的 Tools/Scripts/build-jsc)

        这类项目既不走 configure 也不直接调 make, 而是由脚本代理整个流程。
        在源码根就地构建 (脚本通常依赖仓库内的相对路径), 不拷到 build_dir;
        产物靠 install_files 声明式挑出来 (这类脚本一般无 install 目标)。
        """
        if not pkg.build_script:
            raise RuntimeError(f"{pkg.name}: build_system=script 但未声明 build_script")

        cmd = list(pkg.build_script)
        cmd += pkg.static_args if self.static else pkg.shared_args
        r = self.run(cmd, cwd=src_path, env=self._link_env(pkg),
                    log_file=self.log_dir / f"{pkg.name}_build.log")
        if r.returncode != 0:
            raise RuntimeError(f"{pkg.name}: 构建脚本失败")

        # install_files 的源路径相对于源码根 (就地构建)
        if self.install:
            artifacts.install_declared(self, pkg, src_path, inst_dir)


# ============================================================================
# 配方加载与依赖解析
# ============================================================================

# 仅加载仓库内可信的 Python 配方。
CUSTOM_BUILDERS = {}
SOURCES = {}
PREFETCH = {}
PREFLIGHT = {}
CONFIGURE = {}
ARCHIVE_STEMS = {}
for path in sorted((ROOT / "packages").glob("*/package.py")):
    module = runpy.run_path(str(path))
    definition = module["recipe"](PackageDef)
    if definition.name != path.parent.name:
        raise ValueError(f"{path}: 包名与目录名不一致")
    register(definition)
    if "archive_stem" in module:
        ARCHIVE_STEMS[definition.name] = module["archive_stem"]
    if "configure" in module:
        CONFIGURE[definition.name] = module["configure"]
    if "source" in module:
        SOURCES[definition.name] = module["source"]
    if "prefetch" in module:
        PREFETCH[definition.name] = module["prefetch"]
    if "preflight" in module:
        PREFLIGHT[definition.name] = module["preflight"]
    if "build" in module:
        CUSTOM_BUILDERS[definition.custom_builder] = module["build"]


def configured_package(definition, args):
    """配方钩子只修改本次构建的参数，不改变注册表中的默认值。"""
    pkg = deepcopy(definition)
    if pkg.name in CONFIGURE:
        CONFIGURE[pkg.name](pkg, args)
    return pkg


def release_set() -> list[str]:
    """默认发布集: 标记了 release_default 的包 (保持注册顺序)"""
    return [n for n, p in PACKAGES.items() if p.release_default]


# ============================================================================
# 报告
# ============================================================================

def print_summary(results: list[BuildResult]):
    print(f"\n{'='*78}")
    print(f"{'包':<16} {'版本':<10} {'目标':<22} {'链接':<7} {'产物':<5} {'耗时':<8} {'状态'}")
    print(f"{'-'*78}")
    for r in results:
        status = f"{Colors.GREEN}OK{Colors.RESET}" if r.success else f"{Colors.RED}FAIL{Colors.RESET}"
        print(f"{r.package:<16} {r.version:<10} {r.target:<22} {r.link_type:<7} "
              f"{len(r.outputs):<5} {r.duration_seconds:<8.1f} {status}")
    print(f"{'='*78}")


def save_manifest(results: list[BuildResult], path: Path):
    """保存构建清单 JSON (CI 可解析)"""
    manifest = {
        "build_time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "packages": [asdict(r) for r in results],
    }
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=path.parent, prefix=".manifest-", delete=False) as f:
        tmp = Path(f.name)
        try:
            json.dump(manifest, f, indent=2, ensure_ascii=False)
            f.flush()
            os.replace(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)
    info(f"构建清单已保存: {path}")


# ============================================================================
# CLI
# ============================================================================

def show_packages(name, benchmarks):
    if name and name not in PACKAGES:
        providers = [pkg.name for pkg in PACKAGES.values()
                     if name in pkg.products or pkg.program == name or any(Path(p).name == name for p in pkg.install_files.values())]
        if len(providers) != 1:
            raise ValueError(f"请指定包名: {', '.join(providers) or name}（用 --list 查看）")
        name, = providers
    if not name:
        print("包名               版本           链接方式（首项默认）       发布分组            架构与说明")
    for key, pkg in sorted(PACKAGES.items()):
        if name and key != name:
            continue
        links = [mode for mode, supported in (("static", pkg.supports_static),
                 ("shared", pkg.supports_shared), ("static-libs", pkg.supports_static_libs)) if supported]
        groups = (["release"] if pkg.release_default else []) + (["benchmarks"] if key in benchmarks else [])
        limits = list(pkg.arches) or ["通用"]
        if pkg.glibc_only:
            limits.append("glibc")
        elif pkg.linux_only:
            limits.append("Linux")
        version = pkg.version
        if pkg.git_ref and version in ("main", "master"):
            version = pkg.git_ref[:12]
        print(f"{key:<18} {version:<14} {','.join(links):<26} {','.join(groups) or '-':<19} "
              f"{','.join(limits)}  {pkg.description}")
        if name:
            print("来源:", sources.display_url(pkg.git_url or pkg.archive_source(os.environ)))
            print("版本覆盖:", "固定" if pkg.version_locked else ("git[:REF]" if pkg.git_url else "版本号"))
            if pkg.git_url:
                print("Git 引用:", pkg.git_ref or "HEAD")
            print("默认链接:", pkg.default_linkage, "  构建:", pkg.custom_builder or pkg.build_system)
            print("依赖:", ", ".join(pkg.dependencies) or "无")
            output = list(pkg.install_files.values()) + [p for p in pkg.products if "/usr/bin/" + p not in pkg.install_files.values()]
            print("常用产物:", ", ".join(output) or pkg.program or "按安装清单收集")
            if pkg.single_file:
                print("单文件入口:", pkg.single_file)
            if pkg.note:
                print("说明:", pkg.note)
    if not name:
        print("发布集 (--release):", " ".join(release_set()))
        print("测试集 (--benchmarks):", " ".join(benchmarks))
        print("工具链:", " ".join(p.stem for p in sorted((ROOT / "configs/toolchains").glob("*.json"))))
        print("配置:", " ".join(p.stem for p in sorted((ROOT / "configs/profiles").glob("*.json"))))


def show_plan(args, steps):
    compiler = "Chromium Clang" if steps[0].pkg.name == "v8" else args.compiler
    print("工具链:", args.toolchain or ("本机" if args.native else "PATH"),
          " 编译器:", compiler, "（预览未执行探针）")
    info(f"配置: {args.variant} 参数: {shlex.join(args.flags)}")
    for item in steps:
        pkg = item.pkg
        src = item.source.label if item.source else sources.display_url(pkg.git_url or pkg.archive_source(os.environ))
        if pkg.git_url and (not item.source or item.source.kind == "git"):
            src += f" (ref={pkg.git_ref or 'HEAD'})"
        print(f"{pkg.name:<18} {pkg.pkg_type:<12} {pkg.version:<12} "
              f"{pkg.custom_builder or pkg.build_system:<22} {item.link:<9} {src}")
        mode = "指定" if item.direct else "依赖"
        reason = "手动" if args.jobs else ("内存限制" if item.jobs < args.cpus else "可用 CPU")
        origin = "（沿用配方版本）" if item.source and not item.version_override and item.source.kind != "git" else ""
        print(f"  {mode}{origin}  -j{item.jobs} ({reason}) {pkg.note}".rstrip())
    print("工作目录:", Path(args.work_dir).resolve())
    print("安装目录:", "不安装" if args.no_install else Path(args.install_dir).resolve())
    print("下载目录:", Path(args.download_dir).resolve() if args.download_dir else sources.CACHE / "downloads")


def main():
    parser = argparse.ArgumentParser(
        description="构建本机或交叉目标的软件包。包规格为 名称[@版本][=源码]，多个包用空格分开。",
        allow_abbrev=False, formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=textwrap.dedent("""\
        示例
          %(prog)s mbw coremark
          %(prog)s zlib@1.3.1 zstd --toolchain riscv64-gcc16 --profile rv64gc
          %(prog)s pigz=./pigz --version zlib=1.3.1
          %(prog)s zlib@1.3.1=./zlib.tar.gz mbw=file:///tmp/mbw --dry-run
          %(prog)s fio@git:fio-3.40 --target riscv64-linux-gnu
          %(prog)s --release --toolchain ./cross-aarch64-linux-gnu --strip
          %(prog)s --benchmarks --skip npb --toolchain riscv64-gcc16
          %(prog)s --info python-dynamic
        """),
    )
    parser.add_argument("packages", nargs="*", metavar="包规格")
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--benchmarks", action="store_true", help="选择 benchmarks.txt 中的基准包")
    selection.add_argument("--info", metavar="NAME", help="查看单个包的源码、依赖、产物和限制")
    parser.add_argument("--skip", action="append", default=[], metavar="LIST",
                        help="跳过指定包，支持逗号列表和重复选项；必需依赖被跳过时报错")
    selection.add_argument("--list", action="store_true", help="列出所有可用包")
    parser.add_argument("--target", default="", help="目标三元组 (例: riscv64-linux-gnu)")
    parser.add_argument("--native", action="store_true", help="显式使用本机工具链（默认）")
    linkage = parser.add_argument_group("链接方式（默认按包选择，优先静态）").add_mutually_exclusive_group()
    linkage.add_argument("--static-libs", dest="linkage", action="store_const", const="static-libs",
                         help="静态链接编解码库，保留动态系统库")
    linkage.add_argument("--static", dest="linkage", action="store_const", const="static",
                         help="所有选定包必须支持静态链接")
    linkage.add_argument("--shared", dest="linkage", action="store_const", const="shared",
                         help="所有选定包必须支持动态构建")
    parser.add_argument("--no-install", action="store_true", help="仅构建不安装")
    parser.add_argument("--strip", action="store_true", help="对安装到 bin、sbin 的 ELF 程序执行 strip")
    parser.add_argument("--install-dir", default="", help="安装目录 (默认: 工作目录/install)")
    parser.add_argument("--work-dir", default="", help="工作目录 (默认按配置隔离)")
    parser.add_argument("--download-dir", default="", help="下载目录 (默认: crossbuild/out/cache/downloads)")
    parser.add_argument("--build-dir", default="", help="构建目录 (默认: <work-dir>/build-<target或native>)")
    parser.add_argument("--log-dir", default="", help="日志目录 (默认: <work-dir>/logs-<target或native>)")
    parser.add_argument("-j", "--jobs", type=int, default=os.environ.get("JOBS") or None,
                        help="并行编译线程数（正整数，默认读取 JOBS，其次自动检测）")
    parser.add_argument("--cc", default="", help="C 编译器 (覆盖自动推导)")
    parser.add_argument("--cxx", default="", help="C++ 编译器 (覆盖自动推导)")
    parser.add_argument("--manifest", default="", help="输出构建清单 JSON 路径")
    parser.add_argument("--recipes", action="append", default=[],
                        help="加载额外的包定义 JSON (配置式扩展, 可多次指定)")
    parser.add_argument("--version", action="append", default=[], metavar="[PKG=]VER",
                        help="覆盖版本或 git[:REF]，单包可省略包名")
    selection.add_argument("--all", action="store_true", help="构建所有库类型的包")
    selection.add_argument("--release", action="store_true",
                        help="构建默认发布集，见 --list，不上传")
    parser.add_argument("--dry-run", action="store_true",
                        help="只打印构建计划 (顺序/源码/链接方式), 不下载不构建")

    parser.add_argument("--toolchain", help="配置名、工具链根目录或 bin 目录，自动推导目标")
    parser.add_argument("--profile", help="configs/profiles 下的配置名")
    parser.add_argument("--verbose", action="store_true", help="实时打印阶段日志")
    parser.add_argument("--fetch", action="store_true", help="只获取源码、依赖及辅助归档，不编译")
    parser.add_argument("--src", action="append", default=[], metavar="[PKG=]SRC",
                        help="目录、归档、file/HTTP(S)/FTP URL 或 Git 地址，可重复指定")
    parser.add_argument("--rebuild", action="store_true", help="在新的构建目录中重编，保留源码和缓存")
    parser.add_argument("--march")
    parser.add_argument("--mabi")
    args = parser.parse_intermixed_args()
    if args.jobs is not None and args.jobs < 1:
        parser.error("-j/--jobs 必须为正整数")
    for recipe in args.recipes:
        load_recipes(Path(recipe))
    benchmarks = (ROOT / "benchmarks.txt").read_text().split()
    if args.list or args.info:
        if args.packages or args.src or args.version or args.skip:
            parser.error("查询配方时不能同时指定构建包或覆盖项")
        try:
            show_packages(args.info, benchmarks)
        except ValueError as exc:
            parser.error(str(exc))
        return

    try:
        toolchain.resolve(args)
        args.cpus = plan.cpu_count()
        memory = plan.available_mb() if not args.jobs else None
        steps = plan.resolve(args, PACKAGES, benchmarks, ARCHIVE_STEMS,
                             lambda pkg: plan.jobs_for(pkg, args.jobs, args.cpus, memory))
        if steps[0].pkg.name == "v8" and not args.target:
            args.target = args.cpu + "-linux-gnu"
        args.sources = {s.pkg.name: s.source for s in steps if s.source}
        args.direct = [s.pkg.name for s in steps if s.direct]
        args.version_override = [s.pkg.name for s in steps if s.version_override]
        args.input_key = sources.key([(s.pkg.name, s.pkg.version, s.link, s.source.location if s.source else "")
                                      for s in steps])
        modes = list(dict.fromkeys(s.link for s in steps))
        mode = modes[0] if len(modes) == 1 else "mixed"
        toolchain.set_build_paths(args, mode)
        for item in steps:
            if item.pkg.name in PREFLIGHT:
                PREFLIGHT[item.pkg.name](item.pkg, args)
    except (OSError, ValueError, KeyError) as exc:
        parser.error(str(exc))

    info("构建顺序: " + " -> ".join(s.pkg.name for s in steps))
    info(f"目标: {args.target or 'native'}, 链接: {mode}")
    if args.dry_run:
        show_plan(args, steps)
        return

    # 构建
    try:
        # 共用工作目录和清单，每种链接方式只预检一次，互不修改参数和工具链环境。
        engines = {}
        for link in modes:
            options = argparse.Namespace(**vars(args))
            options.linkage = link
            options.static = link in ("static", "static-libs")
            options.static_libs = link == "static-libs"
            options.shared = link == "shared"
            engines[link] = BuildEngine(options)
    except (ValueError, OSError) as exc:
        parser.error(str(exc))
    with ExitStack() as locks:
        engine = engines[modes[0]]
        dirs = {engine.work_dir}
        if not args.fetch:
            dirs.add(engine.build_base)
        for directory in sorted(dirs):
            lock = locks.enter_context((directory / ".build.lock").open("a"))
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                parser.error(f"目录正在构建: {directory}")
        manifest = Path(args.manifest) if args.manifest else engine.log_dir / "build-manifest.json"
        run_plan(parser, engines, steps, manifest)


def run_plan(parser, engines, steps, manifest):
    if "fetch" in engines:
        engine = engines["fetch"]
        try:
            for step in steps:
                pkg = step.pkg
                if pkg.name in PREFETCH:
                    PREFETCH[pkg.name](engine, pkg)
                with sources.checkout(engine, pkg) as (src, _):
                    ok(f"{pkg.name} 源码: {src}")
        except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as exc:
            parser.error(str(exc))
        return
    try:
        for engine in engines.values():
            if steps[0].pkg.name == "v8":
                engine.options = {"variant": engine.args.variant, "toolchain": engine.args.toolchain,
                                  "toolchain_dir": engine.args.toolchain_dir}
            else:
                toolchain.prepare(engine)
    except (ValueError, OSError, subprocess.CalledProcessError) as exc:
        parser.error(f"工具链预检失败: {exc}")
    completed = {}
    for step in steps:
        pkg = step.pkg
        engine = engines[step.link]
        engine.jobs = step.jobs
        if engine.args.jobs is None and step.jobs < engine.args.cpus:
            info(f"{pkg.name} 按可用内存将自动并发从 {engine.args.cpus} 调整为 {step.jobs}")
        completed[pkg.name] = engine.build_package(pkg, completed)

    results = list(completed.values())
    print_summary(results)
    save_manifest(results, manifest)
    if not results or any(not r.success for r in results):
        sys.exit(1)


if __name__ == "__main__":
    main()
