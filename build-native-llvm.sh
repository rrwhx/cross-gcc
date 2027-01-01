#!/usr/bin/env bash
# Native LLVM/Clang toolchain build script
# 构建可在当前 host 上直接使用的本地 LLVM/Clang 工具链（clang + lld + flang），
# 面向 host（native），使用 host 自带的 libc/libstdc++，不使用交叉 sysroot。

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
source "$SCRIPT_DIR/llvm-common.sh"

setup_error_trap

# ==============================================================================
# 默认版本设置
# ==============================================================================

# 组件版本默认值来自 versions.env (由 lib.sh 加载)，可用环境变量或命令行覆盖

# ==============================================================================
# 参数解析
# ==============================================================================

WORK_DIR=$(pwd)
SRC_DIR=""
DOWNLOAD_DIR=""
BUILD_DIR=""
INSTALL_DIR=""
LOG_DIR=""
LINK_JOBS="${LLVM_LINK_JOBS:-}"
# 默认后端集合（与 build-toolchain-llvm.sh 对称，native clang 亦可交叉到这些后端）
LLVM_TARGETS="AArch64;LoongArch;RISCV;X86"
LLVM_PROJECTS="lld;clang;flang"
LLVM_RUNTIMES="flang-rt;compiler-rt"
CLEAN_BUILD=false
ARCHIVE_RESULT=false
FRESH_BUILD=false
ENABLE_SANITIZER=true
STATIC_BUILD=false

usage() {
    cat <<EOF
用法: $(basename "$0") [选项]

构建当前 host 可直接使用的本地 LLVM/Clang 工具链（clang + lld + flang，使用 host libc）。

  --llvm-ver          LLVM 版本 (默认: $LLVM_VER, 支持 git[:REF])
  --src-dir           已有 llvm-project 源码树根目录 (含 llvm/ 子目录，跳过下载/解压)
  --work-dir          工作目录前缀 (默认: 当前目录)
  --download-dir      源码下载目录 (默认: WORK_DIR/downloads)
  --build-dir         构建目录 (默认: WORK_DIR/build-native-llvm-HOST)
  --install-dir       安装目录 (默认: WORK_DIR/native-HOST, 与 build-native-gcc.sh 同前缀，GCC/LLVM 可共存共用一条 PATH)
  --log-dir           日志目录 (默认: WORK_DIR/logs-native-llvm-HOST)
  --targets           LLVM 构建的后端 (默认: $LLVM_TARGETS)
  --projects          LLVM 启用的项目 (默认: $LLVM_PROJECTS)
  --runtimes          LLVM 启用的运行时 (默认: $LLVM_RUNTIMES)
  --enable-sanitizer / --disable-sanitizer 是否构建 compiler-rt sanitizer 运行库 (默认开启)
  LLVM_LINK_JOBS      环境变量：并行链接作业数，未设置时沿用 LLVM 默认值。
  -j,--jobs           并行编译线程数 (默认: ${JOBS})
  --mirror            首选镜像站域名 (默认按 CN 选择)
  --static            静态链接工具链自身的可执行文件 (clang/lld/flang 等)，产物不依赖 host
                      的 libc/libstdc++，可随意拷贝到同架构机器执行。需要 host 提供 libc.a
                      (glibc-static / libc6-dev) 与 libstdc++.a。目标侧运行时
                      (compiler-rt/flang-rt) 不受影响。会自动关闭 clang 插件与 LLVM dylib，
                      并给构建/日志/安装目录追加 -static 后缀，与动态构建互不干扰。
                      静态链接内存占用较高，必要时设置 LLVM_LINK_JOBS=1。

构建后处理选项:
  --fresh             构建前删除已有的 build/log/install 目录
  --clean             构建完成后删除构建目录和日志目录
  --archive           构建完成后将工具链打包成 tar.xz 并删除原目录

  -h,--help           显示帮助

示例:
  $(basename "$0")
  $(basename "$0") --llvm-ver 22.1.8 --targets X86
  $(basename "$0") --llvm-ver git --projects clang,lld --fresh
  LLVM_LINK_JOBS=2 $(basename "$0") --projects clang,lld --runtimes compiler-rt --static --fresh
EOF
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --llvm-ver)              require_option_value "$@"; LLVM_VER="$2"; shift 2;;
        --src-dir)               require_option_value "$@"; SRC_DIR="$2"; shift 2;;
        --work-dir)              require_option_value "$@"; WORK_DIR="$2"; shift 2;;
        --download-dir)          require_option_value "$@"; DOWNLOAD_DIR="$2"; shift 2;;
        --build-dir)             require_option_value "$@"; BUILD_DIR="$2"; shift 2;;
        --install-dir)           require_option_value "$@"; INSTALL_DIR="$2"; shift 2;;
        --log-dir)               require_option_value "$@"; LOG_DIR="$2"; shift 2;;
        --targets)               require_option_value "$@"; LLVM_TARGETS="$2"; shift 2;;
        --projects)              require_option_value "$@"; LLVM_PROJECTS="$2"; shift 2;;
        --runtimes)              require_option_value "$@"; LLVM_RUNTIMES="$2"; shift 2;;
        --enable-sanitizer)      ENABLE_SANITIZER=true; shift;;
        --disable-sanitizer)     ENABLE_SANITIZER=false; shift;;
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

# 允许使用逗号分隔后端/项目/运行时（更符合 CLI 习惯），内部转换为 CMake 需要的分号
LLVM_TARGETS="${LLVM_TARGETS//,/;}"
LLVM_PROJECTS="${LLVM_PROJECTS//,/;}"
LLVM_RUNTIMES="${LLVM_RUNTIMES//,/;}"

# ==============================================================================
# 前置依赖检查
# ==============================================================================

command -v cmake >/dev/null 2>&1 || error "未找到 cmake，请先安装 cmake"
command -v ninja >/dev/null 2>&1 || error "未找到 ninja，请先安装 ninja-build"

# 上游 clang/flang 不会像 Apple Clang 一样自动查找已安装的 macOS SDK。
# 将 SDK 作为安装后驱动的默认 sysroot；命令行 --sysroot 仍可覆盖它。
MACOS_SDK=""
if [[ "$(uname -s)" == "Darwin" ]]; then
    MACOS_SDK="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" \
        || error "无法定位 macOS SDK，请安装 Xcode Command Line Tools 或设置 SDKROOT"
    [[ "$MACOS_SDK" == /* && -d "$MACOS_SDK" ]] \
        || error "macOS SDK 不存在或不是绝对路径: $MACOS_SDK"
fi

# host 三元组（native: build == host == target）
if command -v gcc >/dev/null 2>&1; then
    HOST_TRIPLE="$(gcc -dumpmachine)"
elif command -v clang >/dev/null 2>&1; then
    HOST_TRIPLE="$(clang -dumpmachine)"
else
    HOST_TRIPLE="$(uname -m)"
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
BUILD_DIR="${BUILD_DIR:-${WORK_DIR}/build-native-llvm-${HOST_TRIPLE}${STATIC_SUFFIX}}"
INSTALL_DIR="${INSTALL_DIR:-${WORK_DIR}/native-${HOST_TRIPLE}${STATIC_SUFFIX}}"
LOG_DIR="${LOG_DIR:-${WORK_DIR}/logs-native-llvm-${HOST_TRIPLE}${STATIC_SUFFIX}}"
canonicalize_dirs DOWNLOAD_DIR BUILD_DIR INSTALL_DIR LOG_DIR

fresh_clean_dirs "$FRESH_BUILD" "$BUILD_DIR" "$LOG_DIR" "$INSTALL_DIR"

# ==============================================================================
# 获取源码
# ==============================================================================

prepare_llvm_source SRC_DIR "$LLVM_VER" "$DOWNLOAD_DIR"

info "host 三元组 (HOST_TRIPLE): ${HOST_TRIPLE}"
info "LLVM 版本: ${LLVM_VER}"
info "构建后端: ${LLVM_TARGETS}"
info "启用项目: ${LLVM_PROJECTS}"
info "启用运行时: ${LLVM_RUNTIMES}"
info "sanitizer: $([[ "$ENABLE_SANITIZER" == true ]] && echo 开启 || echo 关闭)"
info "静态链接: $([[ "$STATIC_BUILD" == true ]] && echo 开启 || echo 关闭)"
info "源码目录: ${SRC_DIR}"
info "工作目录: ${WORK_DIR}"
info "构建目录: ${BUILD_DIR}"
info "安装目录: ${INSTALL_DIR}"
info "日志目录: ${LOG_DIR}"
info "构建线程数: ${JOBS}"

# ==============================================================================
# 构建流程
# ==============================================================================

step "=== 配置 LLVM ==="
CMAKE_EXTRA_ARGS=()
if [[ -n "$MACOS_SDK" ]]; then
    CMAKE_EXTRA_ARGS+=("-DDEFAULT_SYSROOT=${MACOS_SDK}")
fi

llvm_host_options CMAKE_EXTRA_ARGS "$STATIC_BUILD" "$LINK_JOBS"
# 宿主静态链接标志不能传给 compiler-rt 和 flang-rt 子构建。
if [[ $STATIC_BUILD == true ]]; then
    CMAKE_EXTRA_ARGS+=(
        "-DRUNTIMES_CMAKE_ARGS=-DCMAKE_EXE_LINKER_FLAGS="
        "-DBUILTINS_CMAKE_ARGS=-DCMAKE_EXE_LINKER_FLAGS="
    )
fi

# sanitizer 由 compiler-rt 提供，默认开启
SANITIZER_ONOFF=OFF
if [[ "$ENABLE_SANITIZER" == true ]]; then
    SANITIZER_ONOFF=ON
    case ";${LLVM_RUNTIMES};" in
        *";compiler-rt;"*) ;;
        *) warn "已启用 sanitizer 但 --runtimes 未包含 compiler-rt，sanitizer 运行库不会被构建" ;;
    esac
fi

cd "${BUILD_DIR}"

# native: 不设置 LLVM_DEFAULT_TARGET_TRIPLE，默认即 host 三元组
build_step "configure" "${LOG_DIR}" \
    cmake \
    -G Ninja \
    "${SRC_DIR}/llvm" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${INSTALL_DIR}" \
    -DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
    -DLLVM_INCLUDE_TESTS=OFF \
    -DLLVM_TARGETS_TO_BUILD="${LLVM_TARGETS}" \
    -DLLVM_ENABLE_PROJECTS="${LLVM_PROJECTS}" \
    -DLLVM_ENABLE_RUNTIMES="${LLVM_RUNTIMES}" \
    -DCOMPILER_RT_BUILD_SANITIZERS=${SANITIZER_ONOFF} \
    "${CMAKE_EXTRA_ARGS[@]}"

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
echo -e "本地编译器路径: ${GREEN}${INSTALL_DIR}/bin${NC}"
echo -e "日志目录:       ${GREEN}${LOG_DIR}${NC}"
echo ""
echo -e "使用方法:"
echo -e "  ${GREEN}export PATH=\"${INSTALL_DIR}/bin:\$PATH\"${NC}"
echo -e "  ${GREEN}clang --version${NC}"

# 构建后处理
clean_build_dir "$BUILD_DIR" "$LOG_DIR" "$CLEAN_BUILD"
archive_toolchain "$INSTALL_DIR" "$ARCHIVE_RESULT"
