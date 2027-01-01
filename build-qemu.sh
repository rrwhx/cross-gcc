#!/usr/bin/env bash
# 从源码构建 QEMU (qemu-system-* 系统模拟 与 qemu-*-linux-user 用户态模拟)。
# 可选安装构建依赖 (Homebrew / apt / dnf / yum)，克隆源码 (若缺失)，配置 + 编译 + 安装。
# 产物可供 test-qemu-run.sh (系统模拟) 与 test-toolchain.sh (用户态模拟) 使用。
set -euo pipefail

# 获取脚本的绝对路径（在脚本开始时就确定）
if command -v readlink >/dev/null 2>&1; then
    SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
else
    # macOS 兼容性处理
    SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/$(basename "${BASH_SOURCE[0]}")"
fi
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"

source "$SCRIPT_DIR/lib.sh"

setup_error_trap

# ---------------------------------------------------------------------------
# 默认配置
# ---------------------------------------------------------------------------
SRC_DIR=""
BUILD_DIR=""
INSTALL_DIR=""
TARGETS=""
ARCH_LIST=""
REPO="https://${MIRROR:-$DEFAULT_MIRROR}/git/qemu.git"
# QEMU_REF 默认值来自 versions.env (由 lib.sh 加载)，可用环境变量或 --ref 覆盖
REF="$QEMU_REF"
DO_INSTALL=true
DO_DEPS=false
STATIC_BUILD=false
configure_extra_args=()
HOST_OS="$(uname -s)"

usage() {
    cat <<EOF
用法: $(basename "$0") [选项] [-- QEMU 配置参数...]

从源码构建 QEMU。默认构建 riscv64 系统模拟；Linux 主机还构建 Linux 用户态模拟。

  --src-dir DIR     QEMU 源码树根目录，含 configure (默认: ./qemu)
                    缺失时从 --repo 克隆 --ref；已有 Git 源码按 --ref 同步
  --build-dir DIR   out-of-tree 构建目录 (默认: <src-dir>/build)
  --install-dir DIR 安装前缀 (默认: ./qemu-install)
  -a,--arch LIST     架构列表 (逗号分隔), 每个展开为 <arch>-softmmu
                     Linux 主机另加 <arch>-linux-user，32 位 x86 统一映射到 i386
                     (例如: aarch64,loongarch64,riscv64,x86_64)
  -t,--targets LIST  直接指定 QEMU target-list (优先级高于 --arch)
  -j,--jobs N        并行编译线程数 (默认: $JOBS)
  -r,--repo URL      QEMU git 地址，已有 Git 缓存也会校验 origin (默认: $REPO)
     --ref REF       分支/标签/完整提交 SHA (默认: $REF)，命名引用每次同步远端
     --install       执行 make install (默认)
     --no-install    跳过 make install
     --deps          安装系统依赖 (Linux 需 sudo，macOS 使用 Homebrew)
     --no-deps       跳过系统依赖安装 (默认)
     --static        静态链接宿主可执行文件，需提供所用依赖的静态库。
                     系统模拟仍需固件和键盘映射，静态构建不支持 TCG 插件。
                     默认关闭 Pixman 和依赖它的 VNC。具备静态库时可用 -- --enable-pixman 开启。
                     默认构建/安装目录追加 -static 后缀。macOS 不支持此选项。
     --              后续参数原样传给 QEMU configure，例如 --enable-tools
  -h,--help          显示帮助

示例:
  $(basename "$0")                                  # riscv64 系统模拟 (Linux 另加用户态)
  $(basename "$0") -a aarch64,loongarch64,riscv64,x86_64
  $(basename "$0") -t riscv64-linux-user -j 16 --deps         # 首次构建: 自动装依赖 (需 sudo)
  $(basename "$0") -t riscv64-linux-user --static             # 静态 qemu-riscv64，可拷贝
  $(basename "$0") --src-dir ~/qemu --ref master --install-dir ~/qemu_upstream

安装完成后，测试脚本可通过 --qemu-dir 指向 <install-dir>/bin 使用:
  ./test/test-qemu-run.sh --qemu-dir ./qemu-install/bin
  ./test-toolchain.sh --toolchain-dir ./cross-riscv64-linux-gnu --target riscv64-linux-gnu \\
      --run-mode all --qemu-dir ./qemu-install/bin
EOF
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --src-dir)     require_option_value "$@"; SRC_DIR="$2";    shift 2 ;;
        --build-dir)   require_option_value "$@"; BUILD_DIR="$2";  shift 2 ;;
        --install-dir) require_option_value "$@"; INSTALL_DIR="$2";     shift 2 ;;
        -a|--arch)     require_option_value "$@"; ARCH_LIST="$2";  shift 2 ;;
        -t|--targets)  require_option_value "$@"; TARGETS="$2";    shift 2 ;;
        -j|--jobs)     require_option_value "$@"; require_positive_integer "$1" "$2"; JOBS="$2";       shift 2 ;;
        -r|--repo)     require_option_value "$@"; REPO="$2";       shift 2 ;;
        --ref)         require_option_value "$@"; REF="$2";        shift 2 ;;
        --install)     DO_INSTALL=true;  shift  ;;
        --no-install)  DO_INSTALL=false; shift  ;;
        --deps)        DO_DEPS=true;     shift  ;;
        --no-deps)     DO_DEPS=false;    shift  ;;
        --static)      STATIC_BUILD=true; shift ;;
        --)            shift; configure_extra_args=("$@"); break ;;
        -h|--help)     usage ;;
        *) error "未知选项: $1"; usage ;;
    esac
done

require_positive_integer "构建线程数" "$JOBS"

# ---------------------------------------------------------------------------
# 计算 target-list：系统模拟，以及 Linux 主机可用的 Linux 用户态模拟
# ---------------------------------------------------------------------------
if [[ -z "$TARGETS" ]]; then
    IFS=',' read -ra arches <<< "${ARCH_LIST:-riscv64}"
    declare -A seen=()
    parts=()
    for arch in "${arches[@]}"; do
        q=$(qemu_arch_name "$arch")
        [[ -n "$q" ]] || error "--arch 列表不能包含空项"
        [[ -z "${seen[$q]:-}" ]] || continue
        seen[$q]=1
        parts+=("$q-softmmu")
        if [[ "$HOST_OS" == Linux ]]; then
            parts+=("$q-linux-user")
        fi
    done
    TARGETS=$(IFS=,; echo "${parts[*]}")
fi

if [[ "$HOST_OS" != Linux && ",$TARGETS," == *-linux-user,* ]]; then
    error "*-linux-user 目标需要 Linux 主机；当前主机为 $HOST_OS，请使用 --arch 或 *-softmmu。"
fi
if [[ "$HOST_OS" == Darwin && "$STATIC_BUILD" == true ]]; then
    error "macOS 不支持 --static 构建 QEMU，请去掉 --static。"
fi

SRC_DIR="${SRC_DIR:-$PWD/qemu}"
[[ "$SRC_DIR" == /* ]] || SRC_DIR="$PWD/$SRC_DIR"
STATIC_SUFFIX=""
if [[ "$STATIC_BUILD" == true ]]; then
    STATIC_SUFFIX="-static"
fi
BUILD_DIR="${BUILD_DIR:-$SRC_DIR/build$STATIC_SUFFIX}"
INSTALL_DIR="${INSTALL_DIR:-$PWD/qemu-install$STATIC_SUFFIX}"
# 后续会 cd 到构建目录，用户提供的相对目录始终以启动目录为基准。
[[ "$BUILD_DIR" == /* ]] || BUILD_DIR="$PWD/$BUILD_DIR"
[[ "$INSTALL_DIR" == /* ]] || INSTALL_DIR="$PWD/$INSTALL_DIR"

info "源码目录: $SRC_DIR"
info "构建目录: $BUILD_DIR"
info "安装前缀: $INSTALL_DIR"
info "target-list: $TARGETS"
info "构建线程数: $JOBS"
info "静态链接: $([[ "$STATIC_BUILD" == true ]] && echo 开启 || echo 关闭)"

# ---------------------------------------------------------------------------
# 权限助手
# ---------------------------------------------------------------------------
if [[ $EUID -eq 0 ]]; then
    SUDO=""
elif command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
else
    SUDO=""
    warn "非 root 且未找到 sudo；依赖安装可能失败。"
fi

# ---------------------------------------------------------------------------
# 依赖安装
# ---------------------------------------------------------------------------
detect_pm() {
    if [[ "$HOST_OS" == Darwin ]]; then
        if command -v brew >/dev/null 2>&1; then echo brew; else echo unknown; fi
    elif command -v apt-get >/dev/null 2>&1; then echo apt
    elif command -v dnf >/dev/null 2>&1; then echo dnf
    elif command -v yum >/dev/null 2>&1; then echo yum
    else echo unknown
    fi
}

# 静态构建时，只有动态库的 Pixman 也可能通过配置探测，最终导致链接失败。
pixman=auto
for option in "${configure_extra_args[@]}"; do
    case $option in
        --enable-pixman) pixman=enabled ;;
        --disable-pixman) pixman=disabled ;;
    esac
done
if [[ $STATIC_BUILD == true && $pixman == auto ]]; then
    pixman=disabled
    configure_extra_args+=(--disable-pixman)
fi

install_deps_apt() {
    local extra=()
    [[ $pixman == disabled ]] || extra+=(libpixman-1-dev)
    step "通过 apt-get 安装构建依赖"
    export DEBIAN_FRONTEND=noninteractive
    $SUDO apt-get update
    # meson 在 configure 期间需要 git 拉取 wrap 子项目
    # (如 tests/fp/berkeley-softfloat-3.wrap)，即使 QEMU 源码是本地的。
    $SUDO apt-get install -y --no-install-recommends \
        build-essential pkg-config ca-certificates git \
        python3 python3-pip python3-venv python3-tomli \
        ninja-build meson \
        libglib2.0-dev "${extra[@]}" libslirp-dev \
        zlib1g-dev libfdt-dev libcap-ng-dev libattr1-dev \
        flex bison
}

install_deps_yum() {
    local pm="$1" extra=()
    [[ $pixman == disabled ]] || extra+=(pixman-devel)
    step "通过 $pm 安装构建依赖"
    local DNF_OPTS=(--setopt=*.skip_if_unavailable=True --setopt=timeout=15)

    $SUDO "$pm" "${DNF_OPTS[@]}" install -y epel-release || true
    if command -v dnf >/dev/null 2>&1; then
        # 阿里云 epel-aliyuncs-release 会引入 epel-modular 源，其镜像常超时；
        # 禁用它避免后续 dnf 调用卡住。
        $SUDO dnf config-manager --set-disabled epel-modular  2>/dev/null || true
        $SUDO dnf config-manager --set-disabled epel-testing  2>/dev/null || true
        $SUDO dnf config-manager --set-enabled  crb           2>/dev/null || \
        $SUDO dnf config-manager --set-enabled  powertools    2>/dev/null || true
    fi

    $SUDO "$pm" "${DNF_OPTS[@]}" install -y \
        make gcc gcc-c++ pkgconfig python3 python3-pip git \
        ninja-build meson \
        glib2-devel "${extra[@]}" \
        zlib-devel libfdt-devel libcap-ng-devel libattr-devel \
        flex bison ca-certificates
    $SUDO "$pm" "${DNF_OPTS[@]}" install -y libslirp-devel \
        || warn "libslirp-devel 不可用，继续 (不含 slirp 网络)"
}

if [[ "$DO_DEPS" == true ]]; then
    PM="$(detect_pm)"
    case "$PM" in
        brew)
            step "通过 Homebrew 安装构建依赖"
            brew install python ninja meson pkgconf glib pixman libslirp
            ;;
        apt)     install_deps_apt ;;
        dnf|yum) install_deps_yum "$PM" ;;
        unknown) error "未找到当前系统支持的包管理器 (Homebrew / apt-get / dnf / yum)。" ;;
    esac
else
    info "跳过依赖安装 (默认。如需自动安装构建依赖请加 --deps)"
fi

# ---------------------------------------------------------------------------
# 确保 QEMU 的 mkvenv 所需 python 依赖
# QEMU 的 configure 会运行 scripts/mkvenv.py，其导入 tomllib (Python 3.11+ 内置)
# 或在旧版本 Python 上回退到 'tomli'。
# ---------------------------------------------------------------------------
ensure_python_tomli() {
    local py
    py="$(command -v python3 || true)"
    [[ -z "$py" ]] && { warn "未找到 python3"; return 0; }
    if "$py" -c 'import sys; sys.exit(0 if sys.version_info >= (3,11) else 1)' 2>/dev/null; then
        return 0
    fi
    "$py" -c 'import tomli' 2>/dev/null && return 0
    info "为 $py 安装 'tomli'"
    "$py" -m pip install --user tomli 2>/dev/null \
        || "$py" -m pip install tomli 2>/dev/null \
        || $SUDO "$py" -m pip install tomli \
        || warn "安装 tomli 失败；configure 可能失败"
}
ensure_python_tomli

# ---------------------------------------------------------------------------
# 获取源码
# ---------------------------------------------------------------------------
if [[ -f "$SRC_DIR/configure" && ! -e "$SRC_DIR/.git" ]]; then
    info "使用已有 QEMU 源码: $SRC_DIR"
else
    git_clone "$REPO" "$SRC_DIR" 1 "$REF"
    [[ -f "$SRC_DIR/configure" ]] || error "指定 Git 引用不包含 QEMU configure: $REF"
fi
# 后续会切换到构建目录，源码入口需使用绝对路径。
SRC_DIR="$(cd "$SRC_DIR" && pwd -P)"

# ---------------------------------------------------------------------------
# 配置 + 编译 + 安装
# ---------------------------------------------------------------------------
mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"

step "=== 配置 QEMU ==="
if [[ "$STATIC_BUILD" == true ]]; then
    configure_extra_args+=(--static)
fi

"$SRC_DIR/configure" \
    --prefix="$INSTALL_DIR" \
    --target-list="$TARGETS" \
    --disable-werror \
    "${configure_extra_args[@]}"

step "=== 编译 QEMU (并行 $JOBS) ==="
make -j"$JOBS"

if [[ "$DO_INSTALL" == true ]]; then
    step "=== 安装 QEMU 到 $INSTALL_DIR ==="
    make install
    INSTALL_DIR=$(realpath "$INSTALL_DIR")

    if [[ "$STATIC_BUILD" == true ]]; then
        verify_static_binaries "$INSTALL_DIR"/bin/qemu-* || true
    fi

    ok "完成。二进制位于 ${GREEN}${INSTALL_DIR}/bin${NC}"
    info "测试脚本可使用: --qemu-dir ${INSTALL_DIR}/bin"
else
    BUILD_DIR=$(realpath "$BUILD_DIR")
    ok "完成 (跳过安装 --no-install)。二进制位于 ${GREEN}${BUILD_DIR}${NC}"
fi
