#!/usr/bin/env bash
# Cross-compile LLVM/Clang toolchain
set -euo pipefail

# 获取脚本的绝对路径（在脚本开始时就确定）
if command -v readlink >/dev/null 2>&1; then
    SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
else
    SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/$(basename "${BASH_SOURCE[0]}")"
fi
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"

source "$SCRIPT_DIR/lib.sh"
source "$SCRIPT_DIR/llvm-common.sh"

setup_error_trap

# ==============================================================================
# 默认版本设置
# ==============================================================================

# 组件版本默认值来自 versions.env (由 lib.sh 加载)，可用环境变量或命令行覆盖

# ==============================================================================
# 参数解析
# ==============================================================================

ARCH=""
WORK_DIR=$(pwd)
SRC_DIR=""
DOWNLOAD_DIR=""
TOOLCHAIN_DIR=""
TARGET_SYSROOT=""
BUILD_DIR=""
INSTALL_DIR=""
LOG_DIR=""
LINK_JOBS="${LLVM_LINK_JOBS:-}"
CLEAN_BUILD=false
ARCHIVE_RESULT=false
FRESH_BUILD=false
STATIC_BUILD=false

usage() {
    cat <<EOF
用法: $(basename "$0") --arch ARCH [选项]

交叉编译 LLVM/Clang 工具链

  --arch              目标架构 (必填, 例如: aarch64, riscv64, x86_64, loongarch64)
  --llvm-ver          LLVM 版本 (默认: $LLVM_VER, 支持 git[:REF])
  --src-dir           已有 llvm-project 源码树根目录 (含 llvm/ 子目录，跳过下载/解压)
  --work-dir          工作目录前缀 (默认: 当前目录)
  --download-dir      源码下载目录 (默认: WORK_DIR/downloads)
  --toolchain-dir     目标 GCC 工具链目录 (与 --target-sysroot 配对使用)
  --target-sysroot    目标 sysroot 目录 (与 --toolchain-dir 配对使用)
  --build-dir         构建目录 (默认: WORK_DIR/build-llvm-ARCH)
  --install-dir       安装目录 (默认: WORK_DIR/install-llvm-ARCH)
  --log-dir           日志目录 (默认: WORK_DIR/logs-llvm-ARCH)
  LLVM_LINK_JOBS      环境变量：并行链接作业数，未设置时沿用 LLVM 默认值。
  -j,--jobs           并行编译线程数 (默认: ${JOBS})
  --mirror            首选镜像站域名 (默认按 CN 选择)
  --static            静态链接工具链自身的可执行文件 (clang/lld/flang 等)，产物不依赖 host
                      的 libc/libstdc++，可随意拷贝到同架构机器执行。需要 host 提供 libc.a
                      (glibc-static / libc6-dev) 与 libstdc++.a。目标侧运行时
                      (compiler-rt/flang-rt/builtins) 不受影响。会自动关闭 clang 插件与
                      LLVM dylib，并给构建/日志/安装目录追加 -static 后缀。
                      静态链接内存占用较高，必要时设置 LLVM_LINK_JOBS=1。

构建后处理选项:
  --fresh             构建前删除已有的 build/log/install 目录
  --clean             构建完成后删除构建目录和日志目录
  --archive           构建完成后将工具链打包成 tar.xz 并删除原目录

  -h,--help           显示帮助

示例:
  $(basename "$0") --arch riscv64
  $(basename "$0") --arch riscv64 --llvm-ver git
  $(basename "$0") --arch riscv64 --llvm-ver git:llvmorg-22.1.8
  $(basename "$0") --arch aarch64 --src-dir ./llvm-project
  $(basename "$0") --arch aarch64 --toolchain-dir ./cross-aarch64-linux-gnu --target-sysroot ./cross-aarch64-linux-gnu/aarch64-linux-gnu
  LLVM_LINK_JOBS=2 $(basename "$0") --arch riscv64 --static --fresh
EOF
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch)                  require_option_value "$@"; ARCH="$2"; shift 2;;
        --llvm-ver)              require_option_value "$@"; LLVM_VER="$2"; shift 2;;
        --src-dir)               require_option_value "$@"; SRC_DIR="$2"; shift 2;;
        --work-dir)              require_option_value "$@"; WORK_DIR="$2"; shift 2;;
        --download-dir)          require_option_value "$@"; DOWNLOAD_DIR="$2"; shift 2;;
        --toolchain-dir)         require_option_value "$@"; TOOLCHAIN_DIR="$2"; shift 2;;
        --target-sysroot)        require_option_value "$@"; TARGET_SYSROOT="$2"; shift 2;;
        --build-dir)             require_option_value "$@"; BUILD_DIR="$2"; shift 2;;
        --install-dir)           require_option_value "$@"; INSTALL_DIR="$2"; shift 2;;
        --log-dir)               require_option_value "$@"; LOG_DIR="$2"; shift 2;;
        --link-jobs)             error "请通过 LLVM_LINK_JOBS 环境变量设置链接并发";;
        -j|--jobs)               require_option_value "$@"; require_positive_integer "$1" "$2"; JOBS="$2"; shift 2;;
        --mirror)                require_option_value "$@"; MIRROR="$2"; shift 2;;
        --static)                STATIC_BUILD=true; shift;;
        --fresh)                 FRESH_BUILD=true; shift;;
        --clean)                 CLEAN_BUILD=true; shift;;
        --archive)               ARCHIVE_RESULT=true; shift;;
        -h|--help)               usage;;
        *)                       error "未知选项: $1"; usage;;
    esac
done

require_positive_integer "构建线程数" "$JOBS"
if [[ -n "$LINK_JOBS" ]]; then
    require_positive_integer "链接并发数" "$LINK_JOBS"
fi

# ==============================================================================
# 参数验证
# ==============================================================================

if [[ -z "$ARCH" ]]; then
    error "--arch 参数为必需。"
fi

if [[ ( -n "$TOOLCHAIN_DIR" && -z "$TARGET_SYSROOT" ) || ( -z "$TOOLCHAIN_DIR" && -n "$TARGET_SYSROOT" ) ]]; then
    error "--toolchain-dir 和 --target-sysroot 必须同时使用。"
fi

# ==============================================================================
# 环境设置
# ==============================================================================

WORK_DIR=$(realpath "$WORK_DIR")
STATIC_SUFFIX=""
if [[ "$STATIC_BUILD" == true ]]; then
    STATIC_SUFFIX="-static"
fi
DOWNLOAD_DIR="${DOWNLOAD_DIR:-${WORK_DIR}/downloads}"
BUILD_DIR="${BUILD_DIR:-${WORK_DIR}/build-llvm-${ARCH}${STATIC_SUFFIX}}"
INSTALL_DIR="${INSTALL_DIR:-${WORK_DIR}/install-llvm-${ARCH}${STATIC_SUFFIX}}"
LOG_DIR="${LOG_DIR:-${WORK_DIR}/logs-llvm-${ARCH}${STATIC_SUFFIX}}"
canonicalize_dirs DOWNLOAD_DIR BUILD_DIR INSTALL_DIR LOG_DIR

fresh_clean_dirs "$FRESH_BUILD" "$BUILD_DIR" "$LOG_DIR" "$INSTALL_DIR"

# ==============================================================================
# 获取源码
# ==============================================================================

prepare_llvm_source SRC_DIR "$LLVM_VER" "$DOWNLOAD_DIR"

info "目标架构: ${ARCH}"
info "LLVM 版本: ${LLVM_VER}"
info "源码目录: ${SRC_DIR}"
info "工作目录: ${WORK_DIR}"
info "构建目录: ${BUILD_DIR}"
info "安装目录: ${INSTALL_DIR}"
info "日志目录: ${LOG_DIR}"
info "构建线程数: ${JOBS}"
info "静态链接: $([[ "$STATIC_BUILD" == true ]] && echo 开启 || echo 关闭)"

if [[ -n "$TOOLCHAIN_DIR" && -n "$TARGET_SYSROOT" ]]; then
    TOOLCHAIN_DIR=$(realpath "$TOOLCHAIN_DIR")
    TARGET_SYSROOT=$(realpath "$TARGET_SYSROOT")
    info "目标 GCC: ${TOOLCHAIN_DIR}"
    info "目标 Sysroot: ${TARGET_SYSROOT}"
fi

# ==============================================================================
# 构建流程
# ==============================================================================

step "=== 配置 LLVM ==="
CMAKE_EXTRA_ARGS=()

# 主机上的 clang/lld/flang 使用本机平台；运行库子构建始终面向 Linux。
# 仅设置目标三元组不会改变 CMake 的系统判断，Darwin 上会误走 macOS 运行库分支。
# 最终以 ; 拼接传入 runtimes/builtins (compiler-rt / flang-rt)。
runtimes_sub_args=("-DCMAKE_SYSTEM_NAME=Linux")
if [[ -n "$TOOLCHAIN_DIR" && -n "$TARGET_SYSROOT" ]]; then
    runtimes_sub_args+=(
        "-DCMAKE_SYSROOT=${TARGET_SYSROOT}"
        "-DCMAKE_C_FLAGS=--gcc-toolchain=${TOOLCHAIN_DIR}"
        "-DCMAKE_CXX_FLAGS=--gcc-toolchain=${TOOLCHAIN_DIR}"
    )
    if [[ "$ARCH" == "x86_64" ]]; then
        runtimes_sub_args+=("-DCAN_TARGET_i386=OFF")
    fi
fi

llvm_host_options CMAKE_EXTRA_ARGS "$STATIC_BUILD" "$LINK_JOBS"
# 宿主静态链接标志不能传给 compiler-rt 和 flang-rt 子构建。
if [[ $STATIC_BUILD == true ]]; then
    runtimes_sub_args+=("-DCMAKE_EXE_LINKER_FLAGS=")
fi

if [[ ${#runtimes_sub_args[@]} -gt 0 ]]; then
    runtimes_sub_joined="$(IFS=';'; echo "${runtimes_sub_args[*]}")"
    CMAKE_EXTRA_ARGS+=(
        "-DBUILTINS_CMAKE_ARGS=${runtimes_sub_joined}"
        "-DRUNTIMES_CMAKE_ARGS=${runtimes_sub_joined}"
    )
fi

cd "${BUILD_DIR}"

build_step "configure" "${LOG_DIR}" \
    cmake \
    -G Ninja \
    "${SRC_DIR}/llvm" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${INSTALL_DIR}" \
    -DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
    -DLLVM_INCLUDE_TESTS=OFF \
    -DLLVM_TARGETS_TO_BUILD="AArch64;LoongArch;RISCV;X86" \
    -DLLVM_ENABLE_PROJECTS="lld;clang;flang" \
    -DLLVM_ENABLE_RUNTIMES="flang-rt;compiler-rt" \
    -DCOMPILER_RT_BUILD_SANITIZERS=OFF \
    "${CMAKE_EXTRA_ARGS[@]}" \
    -DLLVM_DEFAULT_TARGET_TRIPLE="${ARCH}-unknown-linux-gnu"
    # NOTE: 构建 x86 目标时禁用 i386 运行时的备选方案：
    # 移除 -DLLVM_DEFAULT_TARGET_TRIPLE，改用 -DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON

step "=== 构建 LLVM ==="
cd "${BUILD_DIR}"
build_step "build" "${LOG_DIR}" ninja -j"${JOBS}"

step "=== 安装 LLVM ==="
cd "${BUILD_DIR}"
build_step "install" "${LOG_DIR}" ninja -j"${JOBS}" install

if [[ "$STATIC_BUILD" == true ]]; then
    static_check_paths=()
    for exe in clang clang++ clang-cpp lld ld.lld llvm-ar llvm-nm llvm-objdump \
               llvm-ranlib llvm-strip llvm-config flang flang-new; do
        static_check_paths+=("${INSTALL_DIR}/bin/${exe}")
    done
    verify_static_binaries "${static_check_paths[@]}" || true
fi

# ==============================================================================
# 完成输出
# ==============================================================================

ok "=== LLVM 构建完成 ==="
echo -e "安装目录: ${GREEN}${INSTALL_DIR}${NC}"
echo -e "日志目录: ${GREEN}${LOG_DIR}${NC}"

# 构建后处理
clean_build_dir "$BUILD_DIR" "$LOG_DIR" "$CLEAN_BUILD"
archive_toolchain "$INSTALL_DIR" "$ARCHIVE_RESULT"

