#!/usr/bin/env python3
"""
crossbuild/build.py — 跨平台构建系统

声明式包定义 + 命令式构建后端，支持库/可执行程序的交叉编译与本地编译。
静态/动态链接为一等公民。产物包含源码位置、执行命令、版本等完整元数据。

用法:
  ./crossbuild/build.py --list                           # 列出所有可用包
  ./crossbuild/build.py --only x264,x265 --target riscv64-linux-gnu --static
  ./crossbuild/build.py --only zlib,zstd --target aarch64-linux-gnu --toolchain-dir ./cross-aarch64-linux-gnu
  ./crossbuild/build.py --only champsim --native                        # 本地构建
  ./crossbuild/build.py --only x264 --target riscv64-linux-gnu --no-install --static
"""

import argparse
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
    # 静态/动态支持
    supports_static: bool = True
    supports_shared: bool = True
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
    def default_linkage(self) -> str:
        return "static" if self.supports_static else "shared"

    def resolve_linkage(self, requested) -> str:
        mode = requested or self.default_linkage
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


# ======================== 库 ========================

register(PackageDef(
    name="zlib",
    version="1.3.2",
    description="通用压缩库",
    archive_ext="tar.xz",
    build_system="autotools",
    pkg_type="library",
    # zlib 为手写 configure: 遇到不认识的选项会直接报错退出,
    # 既不认 --host 也不认 --enable-static/--disable-shared; 交叉靠 CC 与 CHOST
    host_arg="",
    link_args_auto=False,
    static_args=["--static"],
    release_default=True,
))

register(PackageDef(
    name="zlib-ng",
    version="2.3.3",
    description="zlib 高性能替代 (SIMD 优化)",
    archive_ext="tar.gz",
    build_system="cmake",
    cmake_args=["-DZLIB_COMPAT=OFF", "-DZLIB_ENABLE_TESTS=OFF"],
    pkg_type="library",
    release_default=True,
))

register(PackageDef(
    name="lz4",
    version="1.10.0",
    description="极快无损压缩 (库 + CLI)",
    archive_ext="tar.gz",
    build_system="make",
    pkg_type="library",
    # 同时产出 liblz4.a 与 lz4 CLI, CLI 必须静态否则进不了 initramfs
    static_link_exe=True,
    release_default=True,
))

register(PackageDef(
    name="zstd",
    version="1.5.7",
    description="Zstandard 压缩 (库 + CLI)",
    archive_ext="tar.gz",
    # 上游 Makefile 不识别 BUILD_SHARED=no；CMake 提供明确的共享库开关。
    build_system="cmake",
    source_subdir="build/cmake",
    cmake_args=["-DZSTD_BUILD_TESTS=OFF"],
    static_args=["-DZSTD_BUILD_SHARED=OFF"],
    pkg_type="library",
    # 同时产出 libzstd.a 与 zstd CLI
    static_link_exe=True,
    release_default=True,
))

register(PackageDef(
    name="snappy",
    version="1.2.2",
    description="Google 快速压缩",
    archive_ext="tar.gz",
    build_system="cmake",
    cmake_args=["-DSNAPPY_BUILD_TESTS=OFF", "-DSNAPPY_BUILD_BENCHMARKS=OFF"],
    pkg_type="library",
    release_default=True,
))

register(PackageDef(
    name="jemalloc",
    version="5.3.1",
    description="高性能内存分配器",
    archive_ext="tar.bz2",
    build_system="autotools",
    configure_args=["EXTRA_CXXFLAGS=-include stdexcept"],
    pkg_type="library",
))

# ======================== 可执行程序 ========================

register(PackageDef(
    name="mbw",
    version="2.0",
    description="内存带宽测试",
    archive_ext="tar.gz",
    build_system="make",
    pkg_type="executable",
    make_args=["mbw", "CFLAGS=-O2"],
    has_install_target=False,
    install_files={"mbw": "/usr/bin/mbw"},
    release_default=True,
))

register(PackageDef(
    name="sqlite3",
    version="3.55.0",
    description="SQLite 数据库 (库 + CLI)",
    archive_ext="tar.gz",
    archive_stem="sqlite-autoconf-3550000",
    build_system="autotools",
    pkg_type="executable",
    # 静态 CLI 由 SQLite 自身控制，不依赖目标环境的行编辑库和动态扩展。
    static_args=["--static-cli-shell", "--disable-readline", "--disable-load-extension"],
    static_link_exe=False,
    release_default=True,
))


register(PackageDef(
    name="fio",
    version="master",
    description="灵活的 I/O 压测工具",
    git_url="https://github.com/axboe/fio.git",
    build_system="autotools",
    pkg_type="executable",
    # fio 手写 configure: 不认 --host, 交叉靠 --cc=<triple>-gcc;
    # 静态链接靠它自己的 --build-static, 无需再注入 -static LDFLAGS
    host_arg="",
    cc_arg="--cc={cc}",
    link_args_auto=False,
    static_args=["--build-static"],
    static_link_exe=False,
    supports_shared=False,
    # 交叉环境下这两个依赖基本不可能满足
    configure_args=["--disable-tcmalloc", "--disable-rdma"],
    release_default=True,
))

register(PackageDef(
    name="strace",
    version="7.3",
    description="系统调用跟踪",
    archive_ext="tar.xz",
    pkg_type="executable",
    build_system="autotools",
    # 只解码目标本身的 ABI，避免交叉编译时检测其他位宽的运行库。
    configure_args=["--enable-mpers=no", "--without-libunwind", "--without-libdw", "--without-libselinux"],
    link_args_auto=False,
    static_env={"LDFLAGS": "-static -pthread"},
    supports_shared=False,
    release_default=True,
))

register(PackageDef(
    name="stress-ng",
    version="0.22.02",
    description="系统压力测试",
    archive_ext="tar.gz",
    pkg_type="executable",
    build_system="make",
    link_args_auto=False,
    static_args=["STATIC=1"],
    make_args=["stress-ng"],
    has_install_target=False,
    install_files={"stress-ng": "/usr/bin/stress-ng"},
    supports_shared=False,
    release_default=True,
))

register(PackageDef(
    name="memtester",
    version="4.7.1",
    description="内存读写校验",
    archive_ext="tar.gz",
    pkg_type="executable",
    build_system="custom",
    custom_builder="build_memtester",
    install_files={"memtester": "/usr/bin/memtester"},
    supports_shared=False,
    release_default=True,
))

register(PackageDef(
    name="iperf3",
    version="3.22.1",
    description="网络吞吐量测试",
    archive_ext="tar.gz",
    archive_stem="iperf-{ver}",
    pkg_type="executable",
    build_system="autotools",
    configure_args=["--without-openssl", "--without-sctp"],
    # QEMU User 11.0 将 TCP_CONGESTION 字符串按整数返回，导致 -J 输出损坏。
    # 3.22.1 的 TCP_USER_TIMEOUT 分支也依赖前一选项声明的 saved_errno。
    static_args=["--enable-static-bin", "iperf3_cv_header_tcp_congestion=no",
                 "iperf3_cv_header_tcp_user_timeout=no"],
    static_link_exe=False,
    supports_shared=False,
    release_default=True,
))

register(PackageDef(
    name="file",
    version="master",
    description="file(1) 文件类型识别 (libmagic)",
    git_url="https://github.com/file/file.git",
    build_system="autotools",
    pkg_type="executable",
    # 仓库只有 configure.ac, 需先 autoreconf -fi 生成 configure
    autoreconf=True,
    link_args_auto=False,
    static_args=["--disable-shared", "--enable-static"],
    shared_args=["--enable-shared"],
    # 链接由 libtool 代理, 它会吞掉 LDFLAGS=-static, 所以不走通用注入;
    # 改为构建后用 libtool 自己的 -all-static 重链 (经 AM_LDFLAGS 传入,
    # Makefile.am 未定义 AM_LDFLAGS, 命令行覆盖无副作用)
    static_link_exe=False,
    post_build_steps=[{"dir": "src", "target": "file", "static_only": True,
                       "rm_first": True, "args": ["AM_LDFLAGS=-all-static"]}],
))

register(PackageDef(
    name="openblas",
    version="develop",
    description="OpenBLAS 线性代数库 (含 benchmark)",
    git_url="https://github.com/OpenMathLib/OpenBLAS.git",
    build_system="make",
    pkg_type="library",
    # make 没有统一的"只建静态库"变量名: lz4 用 BUILD_SHARED=no,
    # OpenBLAS 用 NO_SHARED=1。不关掉则它仍会去链 .so, 而 LDFLAGS=-static
    # 会使共享库链接报 crtbeginT.o 重定位错误 (实测确认)
    link_args_auto=False,
    static_args=["NO_SHARED=1"],
    # 主库构建不需 -static; benchmark 的静态链接由下面的 CFLAGS 负责
    static_link_exe=False,
    # 主库建好后再进 benchmark/ 编 goto 目标。
    # 注: goto 是 make 目标名, 不是文件名 —— 它会产出 172 个 *.goto 基准程序
    # 不硬编码 LIBNAME: 它含检测到的 CPU 微架构与版本号
    # (如 libopenblas_nehalemp-r0.3.19.dev.a), 写死会在其他架构/版本下失效;
    # benchmark/Makefile 会从 ../Makefile.conf 读到正确的 LIBNAME。
    # 同理不带 -m32 (那是 32 位 x86 专用, 与交叉目标无关)
    post_build_steps=[{"dir": "benchmark", "target": "goto",
                       "args": ["CFLAGS=-static"]}],
    # make install 只装库与头文件, benchmark 不在其中;
    # 挑几个典型的进安装树 (全收 172 个会把发布包撑得太大)
    install_files={
        "benchmark/dgemm.goto": "/usr/bin/openblas-bench-dgemm",
        "benchmark/sgemm.goto": "/usr/bin/openblas-bench-sgemm",
        "benchmark/daxpy.goto": "/usr/bin/openblas-bench-daxpy",
    },
))

register(PackageDef(
    name="node",
    version="main",
    description="Node.js 运行时 (全静态)",
    git_url="https://github.com/nodejs/node.git",
    build_system="autotools",
    pkg_type="executable",
    # node 的 configure 是 Python 脚本, 不认 --host/--enable-static
    host_arg="",
    link_args_auto=False,
    # --fully-static: node 自己的全静态开关
    # --openssl-no-asm: 静态链接下绕开 OpenSSL 汇编导致的链接问题
    static_args=["--fully-static", "--openssl-no-asm"],
    static_link_exe=False,  # 已由 --fully-static 处理
    supports_shared=False,
))

register(PackageDef(
    name="jsc",
    version="main",
    description="JavaScriptCore (WebKit JSCOnly 端口)",
    git_url="https://github.com/WebKit/WebKit.git",
    build_system="script",
    pkg_type="framework",
    # WebKit 不走 configure/cmake 直调, 而是由自带脚本代理整个流程
    build_script=["Tools/Scripts/build-jsc", "--jsc-only",
                  "--build-dir=build_static"],
    static_args=["--cmakeargs=-DENABLE_STATIC_JSC=ON"],
    supports_shared=False,
    static_link_exe=False,  # 链接由 build-jsc/cmake 接管
    # build-jsc 无 install 目标, 产物靠声明式挑出
    has_install_target=False,
    install_files={"build_static/bin/jsc": "/usr/bin/jsc"},
))

# ======================== 复杂框架 ========================

register(PackageDef(
    name="champsim",
    version="master",
    description="ChampSim 缓存模拟器",
    git_url="https://github.com/ChampSim/ChampSim.git",
    git_recursive=True,
    build_system="custom",
    custom_builder="build_champsim",
    install_files={"bin/champsim": "/usr/bin/champsim"},
    supports_static=False,
    supports_shared=True,
    pkg_type="framework",
))

register(PackageDef(
    name="sparta",
    version="map_v2",
    description="MAP/Sparta 建模框架",
    git_url="https://github.com/sparcians/map.git",
    git_ref="map_v2",
    git_recursive=True,
    build_system="cmake",
    source_subdir="sparta",
    cmake_args=["-DCMAKE_BUILD_TYPE=Release"],
    pkg_type="framework",
    dependencies=[],  # system deps: libhdf5-dev libsqlite3-dev ...
))

register(PackageDef(
    name="riscv-perf-model",
    version="master",
    description="RISC-V 性能模型 (基于 Sparta)",
    git_url="https://github.com/riscv-software-src/riscv-perf-model.git",
    git_recursive=True,
    build_system="cmake",
    cmake_args=["-DCMAKE_BUILD_TYPE=Release"],
    dependencies=["sparta"],
    pkg_type="framework",
))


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


def detect_cpu_count() -> int:
    return os.cpu_count() or 4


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
        self.jobs = args.jobs or detect_cpu_count()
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
        dest = self.src_dir / pkg.name
        # 与 Bash 构建脚本共用引用解析、缓存校验和更新逻辑；参数不插入 shell 文本。
        cmd = ["bash", "-c",
               'set -euo pipefail; source "$1"; git_clone "$2" "$3" "$4" "$5" "$6"',
               "git-source", str(ROOT.parent / "lib.sh"),
               pkg.git_url, str(dest), "1", pkg.git_ref,
               str(pkg.git_recursive).lower()]
        step(f"获取 Git 源码 {pkg.name} ({pkg.git_ref or 'HEAD'})")
        r = run_cmd(cmd, env=self.env, log_file=self.log_dir / f"{pkg.name}_clone.log", verbose=self.verbose)
        if r.returncode != 0:
            raise RuntimeError(f"获取 Git 源码失败: {pkg.name}")
        # 公共工作树不能将本地修改悄悄带入其它工具链的构建。
        if sources.revision(dest, self.env)[1]:
            raise RuntimeError(f"共享 Git 缓存存在修改，请用 --src-dir 指定本地源码: {dest}")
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
        with tempfile.TemporaryDirectory(prefix=".extract.", dir=self.src_dir) as temp:
            r = run_cmd(["tar", "-xf", str(archive), "-C", temp])
            if r.returncode != 0:
                raise RuntimeError(f"解压失败: {archive}")
            extracted = Path(temp) / dirname
            # 归档根目录与文件名不同时，只从本次解压结果中查找。
            if not extracted.is_dir():
                candidates = [p for p in Path(temp).glob(f"{pkg.name}*") if p.is_dir()]
                if not candidates:
                    raise RuntimeError(f"解压后未找到 {pkg.name} 源码目录")
                extracted = candidates[0]
            extracted.rename(src_path)
        return src_path, url

    # ------------------------------------------------------------------
    # 构建后端
    # ------------------------------------------------------------------

    def build_package(self, pkg: PackageDef) -> BuildResult:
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
            if pkg.custom_builder and pkg.custom_builder not in CUSTOM_BUILDERS:
                raise RuntimeError(f"{pkg.name}: 未注册自定义构建函数 '{pkg.custom_builder}'")
            # 获取源码
            src_path, source_url = resources.enter_context(sources.checkout(self, pkg))
            commit, dirty = sources.revision(src_path, self.env)
            result.source_dir = str(src_path)

            # 输入元数据 (可复现构建所需的全部输入)
            result.inputs = {
                **self.options,
                **result.inputs,
                "source_url": source_url,
                "git_url": "" if self.args.src_dir else pkg.git_url,
                "git_ref": "" if self.args.src_dir else pkg.git_ref,
                "git_commit": commit,
                "source_dirty": dirty,
                "external_source": bool(self.args.src_dir or self.args.v8_root),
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
            if pkg.build_system == "script" or pkg.custom_builder == "build_champsim":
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
        if not self.native and self.target and pkg.name == "zlib":
            # 不声明 CHOST 时，zlib 会按构建主机的 uname 选择链接参数。
            extra["CHOST"] = self.target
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
                    f"-DCMAKE_FIND_ROOT_PATH={self.sysroot}",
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
        if not self.native and "-linux-" in self.target and pkg.name == "lz4":
            # 上游 Makefile 默认用主机 uname 决定 .so/.dylib 及链接选项。
            assigns.append("TARGET_OS=Linux")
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
# 自定义构建函数
# ============================================================================

CUSTOM_BUILDERS: dict = {}


def custom_builder(name):
    def decorator(fn):
        CUSTOM_BUILDERS[name] = fn
        return fn
    return decorator


@custom_builder("build_memtester")
def _build_memtester(engine: BuildEngine, pkg, src_path, build_dir, inst_dir, result):
    # 上游从 conf-cc 和 conf-ld 读取命令，安装目标不支持 DESTDIR。
    # 沿用上游编译选项，直接在独立构建目录生成目标程序。
    cmd = [engine.env["CC"], "-O2", "-DPOSIX", "-D_POSIX_C_SOURCE=200809L",
           "-D_FILE_OFFSET_BITS=64", "-DTEST_NARROW_WRITES", "-static",
           str(src_path / "memtester.c"), str(src_path / "tests.c"), "-o", "memtester"]
    r = engine.run(cmd, cwd=build_dir, env=engine.env, log_file=engine.log_dir / "memtester_build.log")
    if r.returncode != 0:
        raise RuntimeError("memtester 编译失败")
    if engine.install:
        artifacts.install_declared(engine, pkg, build_dir, inst_dir)


@custom_builder("build_champsim")
def _build_champsim(engine: BuildEngine, pkg, src_path, build_dir, inst_dir, result):
    """ChampSim: vcpkg + config.sh + make"""
    # 初始化 vcpkg
    vcpkg_sh = src_path / "vcpkg" / "bootstrap-vcpkg.sh"
    if vcpkg_sh.exists():
        step("初始化 vcpkg")
        r = engine.run(["bash", str(vcpkg_sh)], cwd=src_path)
        if r.returncode != 0:
            raise RuntimeError("vcpkg bootstrap 失败")
        r = engine.run([str(src_path / "vcpkg" / "vcpkg"), "install"], cwd=src_path)
        if r.returncode != 0:
            raise RuntimeError("vcpkg install 失败")

    # 配置
    config_json = src_path / "champsim_config.json"
    if not config_json.exists():
        config_json = src_path / "config.json"
    if config_json.exists():
        step("ChampSim 配置")
        r = engine.run(["./config.sh", str(config_json)], cwd=src_path, env=engine.env,
                    log_file=engine.log_dir / f"{pkg.name}_config.log")
        if r.returncode != 0:
            raise RuntimeError("ChampSim config.sh 失败")

    make_cmd = ["make", f"-j{engine.jobs}"]
    r = engine.run(make_cmd, cwd=src_path, env=engine.env,
                log_file=engine.log_dir / f"{pkg.name}_build.log")
    if r.returncode != 0:
        raise RuntimeError("ChampSim make 失败")
    if engine.install:
        artifacts.install_declared(engine, pkg, src_path, inst_dir)



# ============================================================================
# 依赖解析
# ============================================================================

# 仅加载仓库内可信的 Python 配方。
SOURCES = {}
CONFIGURE = {}
for path in sorted((ROOT / "packages").glob("*/package.py")):
    module = runpy.run_path(str(path))
    definition = module["recipe"](PackageDef)
    register(definition)
    if "configure" in module:
        CONFIGURE[definition.name] = module["configure"]
    if "source" in module:
        SOURCES[definition.name] = module["source"]
    if "build" in module:
        CUSTOM_BUILDERS[definition.custom_builder] = module["build"]


def release_set() -> list[str]:
    """默认发布集: 标记了 release_default 的包 (保持注册顺序)"""
    return [n for n, p in PACKAGES.items() if p.release_default]


def resolve_build_order(names: list[str]) -> list[str]:
    """拓扑排序，确保依赖先构建"""
    visited = set()
    order = []

    def visit(name):
        if name in visited:
            return
        visited.add(name)
        pkg = PACKAGES.get(name)
        if pkg:
            for dep in pkg.dependencies:
                visit(dep)
        order.append(name)

    for n in names:
        visit(n)
    return order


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
    with open(path, "w") as f:
        json.dump(manifest, f, indent=2, ensure_ascii=False)
    info(f"构建清单已保存: {path}")


# ============================================================================
# CLI
# ============================================================================

def main():
    parser = argparse.ArgumentParser(
        description="跨平台构建系统 — 库/程序的交叉编译与本地编译",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=textwrap.dedent("""\
        示例:
          %(prog)s --list
          %(prog)s --release --target riscv64-linux-gnu --toolchain-dir ./cross-riscv64-linux-gnu --static
          %(prog)s --only zlib,zstd --target riscv64-linux-gnu --toolchain-dir ./cross-riscv64-linux-gnu --static
          %(prog)s --only x264,x265 --target riscv64-linux-gnu --toolchain-dir ./cross-riscv64-linux-gnu --static --no-install
          %(prog)s --only coremark --native --static
          %(prog)s --only coremark,champsim --native
          %(prog)s --only sparta,riscv-perf-model --native
          %(prog)s --only myprog --native --recipes my-recipes.json    # 配置式扩展
        """),
    )

    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--only", action="append", default=[], metavar="LIST",
                           help="仅构建指定包，支持逗号列表和重复选项")
    parser.add_argument("--skip", action="append", default=[], metavar="LIST",
                        help="跳过指定包，支持逗号列表和重复选项；必需依赖被跳过时报错")
    parser.add_argument("--list", action="store_true", help="列出所有可用包")
    parser.add_argument("--target", default="", help="目标三元组 (例: riscv64-linux-gnu)")
    parser.add_argument("--native", action="store_true", help="本地构建")
    parser.add_argument("--toolchain-dir", default="", help="工具链根目录")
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
    selection.add_argument("--all", action="store_true", help="构建所有库类型的包")
    selection.add_argument("--release", action="store_true",
                        help="构建默认发布集 (几个典型且简单的包, 见 --list 的发布列)")
    parser.add_argument("--dry-run", action="store_true",
                        help="只打印构建计划 (顺序/源码/链接方式), 不下载不构建")

    parser.add_argument("--toolchain", help="configs/toolchains 下的配置名")
    parser.add_argument("--profile", help="configs/profiles 下的配置名")
    parser.add_argument("--verbose", action="store_true", help="实时打印阶段日志")
    parser.add_argument("--fetch", action="store_true", help="仅获取源码和依赖包源码，跳过工具链预检")
    parser.add_argument("--src-dir", help="复用一个包的本地源码，保留工作树修改")
    parser.add_argument("--rebuild", action="store_true", help="在新的构建目录中重编，保留源码和缓存")
    parser.add_argument("--v8-root", help="复用已同步、已打补丁的 V8 源码目录")
    parser.add_argument("--march")
    parser.add_argument("--mabi")
    args = parser.parse_args()
    if args.only == ["v8"] and not args.target and not args.native and not args.toolchain:
        args.target = "riscv64-linux-gnu"
    if not (args.native or args.target or args.toolchain):
        args.toolchain = "riscv64-gcc15"
    try:
        toolchain.resolve(args)
    except (OSError, ValueError, KeyError) as exc:
        parser.error(str(exc))
    if args.jobs is not None and args.jobs < 1:
        parser.error("-j/--jobs 必须为正整数")

    # 配置式扩展: 从 JSON 加载/覆盖包定义 (无需修改本脚本即可新增构建)
    for recipe in args.recipes:
        load_recipes(Path(recipe))

    def package_names(values, option):
        names = []
        for value in values:
            for name in value.split(","):
                if not name:
                    parser.error(f"{option} 的包名列表不能为空或包含空项")
                if name not in PACKAGES:
                    parser.error(f"未知包: {name} ({option}，用 --list 查看可用包)")
                if name not in names:
                    names.append(name)
        return names

    only_names = package_names(args.only, "--only")
    skip_names = set(package_names(args.skip, "--skip"))

    # --list
    if args.list:
        print(f"\n{'包名':<16} {'类型':<10} {'版本':<10} {'构建系统':<8} 静态  动态  默认    发布  说明")
        print("-" * 110)
        for name, pkg in sorted(PACKAGES.items()):
            static_mark = "✓" if pkg.supports_static else "✗"
            shared_mark = "✓" if pkg.supports_shared else "✗"
            rel_mark = "✓" if pkg.release_default else ""
            print(f"{name:<18} {pkg.pkg_type:<12} {pkg.version:<12} {pkg.build_system:<12} "
                  f"{static_mark:<5} {shared_mark:<5} {pkg.default_linkage:<7} {rel_mark:<5} {pkg.description}")
        print(f"\n发布集 (--release): {' '.join(release_set()) or '无'}\n")
        return

    # 确定要构建的包
    if args.release:
        names = release_set()
        if not names:
            error("发布集为空 (无包标记 release_default)")
            sys.exit(1)
    elif only_names:
        names = only_names
    elif args.all or args.skip:
        names = [n for n, p in PACKAGES.items() if p.pkg_type == "library"]
    else:
        parser.print_help()
        sys.exit(1)

    names = [name for name in names if name not in skip_names]
    if not names:
        parser.error("未选中任何包，请检查 --only 和 --skip")

    # 依赖解析
    names = resolve_build_order(names)
    skipped_dependencies = skip_names.intersection(names)
    if skipped_dependencies:
        parser.error(f"必需依赖被 --skip 排除: {', '.join(sorted(skipped_dependencies))}")
    for name in names:
        if name not in PACKAGES:
            parser.error(f"依赖包未定义: {name}")
    if args.fetch and args.rebuild:
        parser.error("--fetch 与 --rebuild 不能组合")
    if args.src_dir and (len(names) != 1 or args.v8_root):
        parser.error("--src-dir 仅用于单个包，不能与 --v8-root 组合")
    if args.src_dir and names == ["v8"]:
        args.v8_root = args.src_dir
    if args.linkage == "static-libs" and set(names) - {"x264", "x265"}:
        parser.error("--static-libs 当前仅支持 x264 和 x265")
    if args.v8_root and names != ["v8"]:
        parser.error("--v8-root 仅用于单独构建 v8")
    if "v8" in names and (names != ["v8"] or args.target != "riscv64-linux-gnu"
                          or args.flags or args.toolchain_dir or args.cc or args.cxx):
        parser.error("V8 单独构建，固定使用内置 Clang、riscv64-linux-gnu 和默认 ISA")
    # 在创建目录和预检工具链之前，统一确定各包的链接方式。预取无需链接。
    try:
        plan = {name: ("fetch" if args.fetch else PACKAGES[name].resolve_linkage(args.linkage))
                for name in names}
    except ValueError as exc:
        parser.error(str(exc))
    modes = list(dict.fromkeys(plan.values()))
    mode = modes[0] if len(modes) == 1 else "mixed"
    toolchain.set_build_paths(args, mode)
    info(f"构建顺序: {' -> '.join(names)}")
    info(f"目标: {args.target or 'native'}, 链接: {mode}")

    # --dry-run: 只展示计划
    if args.dry_run:
        print(f"\n{'包':<18} {'类型':<12} {'构建':<12} {'链接':<8} {'源码'}")
        print("-" * 96)
        info(f"配置: {args.variant} 参数: {shlex.join(args.flags)}")
        for name, link in plan.items():
            pkg = PACKAGES[name]
            src = args.src_dir or args.v8_root or pkg.git_url or pkg.archive_source(os.environ)
            if not (args.src_dir or args.v8_root) and pkg.git_url:
                src += f" (ref={pkg.git_ref or 'HEAD'})"
            print(f"{name:<18} {pkg.pkg_type:<12} "
                  f"{(pkg.custom_builder or pkg.build_system):<12} {link:<8} {src}")
        print(f"\n安装: {'是' if not args.no_install else '否'}"
              f"  并行: {args.jobs or detect_cpu_count()}"
              f"  工作目录: {Path(args.work_dir).resolve()}\n")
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
        run_plan(parser, engines, plan, manifest)


def run_plan(parser, engines, plan, manifest):
    if "fetch" in engines:
        engine = engines["fetch"]
        try:
            for name in plan:
                with sources.checkout(engine, PACKAGES[name]) as (src, _):
                    ok(f"{name} 源码: {src}")
        except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as exc:
            parser.error(str(exc))
        return
    try:
        for engine in engines.values():
            if "v8" in plan:
                engine.options = {"variant": engine.args.variant}
            else:
                toolchain.prepare(engine)
    except (ValueError, OSError, subprocess.CalledProcessError) as exc:
        parser.error(f"工具链预检失败: {exc}")
    results = []
    for name, link in plan.items():
        engine = engines[link]
        pkg = PACKAGES[name]
        if name in CONFIGURE:
            CONFIGURE[name](pkg, engine.args)
        results.append(engine.build_package(pkg))

    print_summary(results)
    save_manifest(results, manifest)
    if not results or any(not r.success for r in results):
        sys.exit(1)


if __name__ == "__main__":
    main()
