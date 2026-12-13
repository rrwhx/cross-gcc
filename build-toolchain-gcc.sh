#!/usr/bin/env bash
# Cross GCC toolchain build script
# 支持通过 --arch 和 --libc 构建交叉编译工具链（binutils, gcc, Linux 头文件, glibc/musl）。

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

# CC 随后会切换为交叉编译器；本机辅助程序必须保留独立的编译器。
# Kbuild 的 HOSTCC/HOSTCXX 还必须通过 make 命令行传入，否则会被其默认值覆盖。
BUILD_CC="${BUILD_CC:-${CC:-gcc}}"
HOSTCC="${HOSTCC:-$BUILD_CC}"
HOSTCXX="${HOSTCXX:-${CXX:-g++}}"

# 默认版本设置
# 组件版本默认值来自 versions.env (由 lib.sh 加载)，可用环境变量或命令行覆盖

# 初始化参数
ARCH=""; LIBC=""
DOWNLOAD_DIR=""; SRC_DIR=""; BUILD_DIR=""; LOG_DIR=""; INSTALL_DIR=""; WORK_DIR=""
# MIRROR 默认值由 lib.sh 提供，可通过 --mirror 覆盖
CLEAN_BUILD=false
ARCHIVE_RESULT=false
ENABLE_SANITIZER=false
ENABLE_GDB=false
FRESH_BUILD=false
STATIC_BUILD=false

# 显示用法
usage() {
    cat <<EOF
用法: $(basename "$0") --arch ARCH --libc LIBC [选项]
  --arch         目标架构 (arm|aarch64|loongarch32|loongarch64|riscv32|riscv64|i686|x86_64|mips|mipsel|mips64|mips64el)
  --libc         libc 类型 (glibc|musl)
  --work-dir     工作目录前缀 (默认: 当前目录)
  --download-dir 源码下载目录 (默认: WORK_DIR/downloads)
  --src-dir      多组件源码父目录，脚本在其下创建 gcc-<版本> 等子目录
                 (默认: 与 download-dir 相同；目录不存在时自动创建)
  --build-dir    构建工作目录 (默认: WORK_DIR/build-TARGET)
  --log-dir      日志目录 (默认: WORK_DIR/logs-TARGET)
  --install-dir  工具链安装前缀 (默认: WORK_DIR/cross-TARGET)
  -j,--jobs      构建线程数 (默认: $JOBS)
  --mirror       下载镜像源 (默认: $MIRROR, 推荐: mirrors.tuna.tsinghua.edu.cn, mirrors.bfsu.edu.cn, mirror.nju.edu.cn)

版本控制选项(支持 'git[:REF]' 格式):
  --binutils-ver binutils 版本 (默认: $BINUTILS_VER)
  --gcc-ver      gcc 版本 (默认: $GCC_VER)
  --glibc-ver    glibc 版本 (默认: $GLIBC_VER)
  --musl-ver     musl 版本 (默认: $MUSL_VER)
  --linux-ver    linux 内核版本 (默认: $LINUX_VER)
                 git 格式: git | git:REF；命名引用每次同步远端，完整提交 SHA 固定
                 REF 支持分支、标签、完整提交 SHA；同名引用使用 refs/heads/ 或 refs/tags/

构建后处理选项:
  --enable-sanitizer 开启 GCC sanitizer (默认关闭)
  --enable-gdb / --disable-gdb 是否编译 gdb (默认关闭, 需 binutils 使用 git 源)
  --static         静态链接工具链自身的可执行文件 (交叉 gcc/as/ld 等)，产物不依赖 host
                   的 libc/libstdc++，可随意拷贝到同架构机器执行。需要 host 提供 libc.a
                   (如 glibc-static / libc6-dev)。目标侧的 glibc/musl 与 libgcc_s/
                   libstdc++ 运行库不受影响，仍按原方式构建。
                   注意: 静态构建会失去两项能力 —
                   1) liblto_plugin 只生成静态库 (不生成 .so)，ld 的 LTO 插件不可用，
                      -fuse-linker-plugin 报错；-flto 改走 lto-wrapper 路径，
                      已验证 (含静态库归档) 链接结果正常。
                   2) cc1 的插件支持被关闭，-fplugin 不可用。
                   与 --enable-gdb 同用时: 需要 host 提供 libgmp.a/libmpfr.a (缺失则报错)，
                   并关闭 gdb 的 TUI/python/gdbserver 以保证全静态链接。
                   构建/日志/安装目录会自动追加 -static 后缀，与动态构建互不干扰。
  --fresh          构建前删除已有的 build/log/install 目录
  --clean          构建完成后删除构建目录和日志目录
  --archive        构建完成后将工具链打包成 tar.xz 并删除原目录

  -h,--help      显示帮助
示例:
  $(basename "$0") --arch aarch64 --libc glibc
  $(basename "$0") --arch riscv64 --libc glibc --gcc-ver git
  $(basename "$0") --arch riscv64 --libc musl --static --fresh
  $(basename "$0") --arch riscv64 --libc musl --gcc-ver git:releases/gcc-16.1.0
EOF
    exit 0
}

# 解析参数
while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch)        require_option_value "$@"; ARCH="$2"; shift 2;;
        --libc)        require_option_value "$@"; LIBC="$2"; shift 2;;
        --work-dir)    require_option_value "$@"; WORK_DIR="$2"; shift 2;;
        --download-dir)require_option_value "$@"; DOWNLOAD_DIR="$2"; shift 2;;
        --src-dir)     require_option_value "$@"; SRC_DIR="$2"; shift 2;;
        --build-dir)   require_option_value "$@"; BUILD_DIR="$2"; shift 2;;
        --log-dir)     require_option_value "$@"; LOG_DIR="$2"; shift 2;;
        --install-dir) require_option_value "$@"; INSTALL_DIR="$2"; shift 2;;
        -j|--jobs)     require_option_value "$@"; require_positive_integer "$1" "$2"; JOBS="$2"; shift 2;;
        --mirror)      require_option_value "$@"; MIRROR="$2"; shift 2;;
        --binutils-ver)require_option_value "$@"; BINUTILS_VER="$2"; shift 2;;
        --gcc-ver)     require_option_value "$@"; GCC_VER="$2"; shift 2;;
        --glibc-ver)   require_option_value "$@"; GLIBC_VER="$2"; shift 2;;
        --musl-ver)    require_option_value "$@"; MUSL_VER="$2"; shift 2;;
        --linux-ver)   require_option_value "$@"; LINUX_VER="$2"; shift 2;;
        --enable-sanitizer) ENABLE_SANITIZER=true; shift;;
        --enable-gdb)  ENABLE_GDB=true; shift;;
        --disable-gdb) ENABLE_GDB=false; shift;;
        --fresh)       FRESH_BUILD=true; shift;;
        --static)      STATIC_BUILD=true; shift;;
        --clean)       CLEAN_BUILD=true; shift;;
        --archive)     ARCHIVE_RESULT=true; shift;;
        -h|--help)     usage;;
        *)             error "未知选项: $1"; usage;;
    esac
done

require_positive_integer "构建线程数" "$JOBS"

# 检查必须参数
if [[ -z "$ARCH" || -z "$LIBC" ]]; then
    error "--arch 和 --libc 参数为必需。"
    usage
fi

ARCH=$(echo "$ARCH" | tr '[:upper:]' '[:lower:]')
LIBC=$(echo "$LIBC" | tr '[:upper:]' '[:lower:]')

# 验证参数合法性
case "$ARCH" in
    arm|aarch64|loongarch32|loongarch64|riscv32|riscv64|i686|x86_64|mips|mipsel|mips64|mips64el) ;;
    *) error "不支持的架构: $ARCH"; exit 1;;
esac
case "$LIBC" in
    glibc|musl) ;;
    *) error "不支持的 libc 类型: $LIBC"; exit 1;;
esac

info "目标架构: $ARCH"
info "libc 类型: $LIBC"

# 显示版本信息
info "=== 组件版本信息 ==="
info "Binutils 版本: $BINUTILS_VER"
info "GCC 版本: $GCC_VER"
info "Glibc 版本: $GLIBC_VER"
info "Musl 版本: $MUSL_VER"
info "Linux 内核版本: $LINUX_VER"

# 根据架构和 libc 设置 TARGET 三元组
case "$ARCH" in
    arm)         CROSS_KERNEL_NAME="arm"       ;;
    aarch64)     CROSS_KERNEL_NAME="arm64"     ;;
    loongarch*)  CROSS_KERNEL_NAME="loongarch" ;;
    riscv*)      CROSS_KERNEL_NAME="riscv"     ;;
    i686|x86_64) CROSS_KERNEL_NAME="x86"       ;;
    mips*)       CROSS_KERNEL_NAME="mips"      ;;
esac

if [[ "$LIBC" == "glibc" ]]; then
    TARGET="${ARCH}-linux-gnu"
else
    TARGET="${ARCH}-linux-musl"
fi

if [[ "$ARCH" == mips64* ]]; then
    TARGET="${TARGET}abi64"
fi

if [[ "$ARCH" == "arm" ]]; then
    TARGET="${TARGET}eabihf"
fi

info "目标三元组 (TARGET) 已设置为: $TARGET"

gcc_extra_args=()
if [[ "$ENABLE_SANITIZER" == false ]]; then
    gcc_extra_args+=(--disable-libsanitizer)
else
    case "$TARGET" in
        riscv64-linux-musl|mips64el-linux-muslabi64|mips64-linux-muslabi64|mipsel-linux-musl|mips-linux-musl|i686-linux-musl|arm-linux-musleabihf)
            warn "目标 $TARGET 不支持 sanitizer，强制禁用 (--disable-libsanitizer)"
            gcc_extra_args+=(--disable-libsanitizer)
            ;;
    esac
fi

glibc_extra_args=()
case "$TARGET" in
    aarch64-linux-gnu) glibc_extra_args+=(libc_cv_slibdir=/usr/lib64) ;;
    x86_64-linux-gnu)  glibc_extra_args+=(libc_cv_slibdir=/usr/lib) ;;
esac

musl_extra_args=()
case "$ARCH" in
    mips64el) musl_extra_args+=(--libdir=/usr/lib64) ;;
    mips64) musl_extra_args+=(--libdir=/usr/lib64) ;;
esac

# 静态链接处理
# binutils 的可执行文件由 libtool 链接: libtool 会把 -static 降级理解为"优先选用静态库",
# 只有 -all-static 才真正生成全静态可执行文件; 而 configure 会把空的 LDFLAGS 写进
# Makefile, 环境变量不生效, 必须用 make 命令行覆盖 (优先级最高且传递给子 make)。
# 但 -all-static 不能出现在 configure 阶段 (gcc 不认识该选项, 子目录 configure 会报
# "C compiler cannot create executables"), 所以先 make configure-host 跑完全部子目录
# configure, 再带 LDFLAGS=-all-static 编译链接。
# gcc 的 host 工具 (xgcc/cc1/cc1plus) 不经 libtool, configure 阶段 LDFLAGS=-static 即可;
# GCC 顶层把 host 的 LDFLAGS 与 target 的 LDFLAGS_FOR_TARGET 分开传递, 所以目标侧的
# libgcc_s.so/libstdc++.so 仍按共享方式构建。glibc/musl 与 Linux 头文件各自独立配置,
# 完全不读取这里的变量, 因此目标 C 库不受影响 (切勿改成 export LDFLAGS)。
binutils_static_args=()
binutils_make_args=()
gdb_static_args=()
gcc_static_args=()
gcc_configure_env=()
# binutils 功能开关默认值 (动态构建): 启用 gold 与链接期 LTO 插件
binutils_feature_args=(--enable-gold=yes --enable-plugins)
STATIC_SUFFIX=""
if [[ "$STATIC_BUILD" == true ]]; then
    STATIC_SUFFIX="-static"
    # 关闭 gold (C++/libtool, 静态链接易出问题); 保留 plugins: libtool 安装 .a 时会调用
    # `ranlib --plugin`, 关闭 plugins 会让新装的静态 ranlib 不认识该选项而导致安装失败。
    binutils_feature_args=(--disable-gold --enable-plugins)
    binutils_static_args+=(--disable-shared)
    binutils_make_args=("LDFLAGS=-all-static")

    gcc_static_args+=(--disable-plugin)
    gcc_configure_env=(env "LDFLAGS=-static")

    # gdb 随 binutils 树一起编译，额外关闭依赖动态加载的组件 (python/TUI/gdbserver)。
    # gdb 14+ 依赖的 GMP/MPFR 静态库须由 host 提供 (启用 gdb 时会先校验)。
    gdb_static_args=(--with-static-standard-libraries
                     --without-python --disable-tui --disable-gdbserver)

    if ! host_has_static_lib libc.a; then
        warn "未找到 libc.a，静态链接可能失败。请安装 glibc-static (RPM) 或 libc6-dev (DEB)。"
    fi
fi

# 根据 --enable-gdb/--disable-gdb 决定 binutils 是否编译 gdb
# gdb 仅存在于 binutils git 源 (binutils-gdb.git) 中，release tarball 不含 gdb
binutils_gdb_args=()
if [[ "$BINUTILS_VER" == git* ]]; then
    if [[ "$ENABLE_GDB" == true ]]; then
        [[ "$STATIC_BUILD" == true ]] && require_static_gdb_libs
        binutils_gdb_args+=(--enable-gdb "${gdb_static_args[@]}")
    else
        binutils_gdb_args+=(--disable-gdb --disable-sim)
    fi
elif [[ "$ENABLE_GDB" == true ]]; then
    warn "启用 gdb 需要 binutils 使用 git 源 (--binutils-ver git[:REF])，当前为 release tarball(不含 gdb)，gdb 将不会被编译"
fi

# 设置默认目录
if [[ -n "$WORK_DIR" ]]; then
    mkdir -p "$WORK_DIR"
fi
BASE_DIR="${WORK_DIR:-$PWD}"
DOWNLOAD_DIR="${DOWNLOAD_DIR:-$BASE_DIR/downloads}"
SRC_DIR="${SRC_DIR:-$DOWNLOAD_DIR}"
BUILD_DIR="${BUILD_DIR:-$BASE_DIR/build-$TARGET$STATIC_SUFFIX}"
LOG_DIR="${LOG_DIR:-$BASE_DIR/logs-$TARGET$STATIC_SUFFIX}"
INSTALL_DIR="${INSTALL_DIR:-$BASE_DIR/cross-$TARGET$STATIC_SUFFIX}"
canonicalize_dirs DOWNLOAD_DIR SRC_DIR BUILD_DIR LOG_DIR INSTALL_DIR

fresh_clean_dirs "$FRESH_BUILD" "$BUILD_DIR" "$LOG_DIR" "$INSTALL_DIR"

if [[ "$BINUTILS_VER" == git* ]]; then
    SRC_DIR_BINUTILS="$SRC_DIR/binutils"
else
    SRC_DIR_BINUTILS="$SRC_DIR/binutils-${BINUTILS_VER}"
fi

if [[ "$GCC_VER" == git* ]]; then
    SRC_DIR_GCC="$SRC_DIR/gcc"
else
    SRC_DIR_GCC="$SRC_DIR/gcc-${GCC_VER}"
fi

if [[ "$GLIBC_VER" == git* ]]; then
    SRC_DIR_GLIBC="$SRC_DIR/glibc"
else
    SRC_DIR_GLIBC="$SRC_DIR/glibc-${GLIBC_VER}"
fi

if [[ "$MUSL_VER" == git* ]]; then
    SRC_DIR_MUSL="$SRC_DIR/musl"
else
    SRC_DIR_MUSL="$SRC_DIR/musl-${MUSL_VER}"
fi

if [[ "$LINUX_VER" == git* ]]; then
    SRC_DIR_LINUX="$SRC_DIR/linux"
else
    SRC_DIR_LINUX="$SRC_DIR/linux-${LINUX_VER}"
fi

# 设置各组件构建目录
BUILD_DIR_BINUTILS="$BUILD_DIR/build-binutils"
BUILD_DIR_GCC_INITIAL="$BUILD_DIR/build-gcc-initial"
BUILD_DIR_GCC_FINAL="$BUILD_DIR/build-gcc-final"
BUILD_DIR_LINUX_HEADERS="$BUILD_DIR/build-linux-headers"
BUILD_DIR_GLIBC="$BUILD_DIR/build-glibc"
BUILD_DIR_MUSL="$BUILD_DIR/build-musl"

LOG_DIR_BINUTILS="$LOG_DIR/binutils"
LOG_DIR_GCC_INITIAL="$LOG_DIR/gcc-initial"
LOG_DIR_GCC_FINAL="$LOG_DIR/gcc-final"
LOG_DIR_GLIBC="$LOG_DIR/glibc"
LOG_DIR_MUSL="$LOG_DIR/musl"

# 设置安装前缀和目标 sysroot
TARGET_SYSROOT="$INSTALL_DIR/$TARGET"
mkdir -p "$TARGET_SYSROOT"
info "工具链安装前缀: $INSTALL_DIR"
info "目标 sysroot: $TARGET_SYSROOT"
info "下载目录: $DOWNLOAD_DIR"
info "源码目录: $SRC_DIR"
info "构建目录: $BUILD_DIR"
info "日志目录: $LOG_DIR"
info "构建线程数: $JOBS"
info "静态链接: $([[ "$STATIC_BUILD" == true ]] && echo 开启 || echo 关闭)"

step "下载源代码"
dl_files=()

fetch_source "$BINUTILS_VER" "$SRC_DIR_BINUTILS" "https://${MIRROR}/git/binutils-gdb.git" "https://${MIRROR}/gnu/binutils/binutils-${BINUTILS_VER}.tar.xz"
fetch_source "$GCC_VER" "$SRC_DIR_GCC" "https://${MIRROR}/git/gcc.git" "https://${MIRROR}/gnu/gcc/gcc-${GCC_VER}/gcc-${GCC_VER}.tar.xz"
LINUX_MAJOR_VER="${LINUX_VER%%.*}"
fetch_source "$LINUX_VER" "$SRC_DIR_LINUX" "https://${MIRROR}/git/linux.git" "https://${MIRROR}/kernel/v${LINUX_MAJOR_VER}.x/linux-${LINUX_VER}.tar.xz"

if [[ "$LIBC" == "glibc" ]]; then
    fetch_source "$GLIBC_VER" "$SRC_DIR_GLIBC" "https://${MIRROR}/git/glibc.git" "https://${MIRROR}/gnu/glibc/glibc-${GLIBC_VER}.tar.xz"
elif [[ "$LIBC" == "musl" ]]; then
    # 原下载地址: https://musl.libc.org/releases/musl-${MUSL_VER}.tar.gz
    fetch_source "$MUSL_VER" "$SRC_DIR_MUSL" "https://github.com/kraj/musl" "https://mirrors.nju.edu.cn/macports/distfiles/musl/musl-${MUSL_VER}.tar.gz"
fi

download_dl_files "$DOWNLOAD_DIR"

# 解压源码
step "解压源代码"
extract_dl_files "$DOWNLOAD_DIR" "$SRC_DIR"

# 构建Binutils
step "=== 构建 Binutils ==="
mkdir -p "$BUILD_DIR_BINUTILS"
cd "$BUILD_DIR_BINUTILS" || error "无法进入构建目录"

build_step "configure" "${LOG_DIR_BINUTILS}" \
    "$SRC_DIR_BINUTILS/configure" \
    --target="$TARGET" \
    --prefix="$INSTALL_DIR" \
    --disable-multilib \
    "${binutils_feature_args[@]}" \
    --disable-gprofng \
    "${binutils_gdb_args[@]}" \
    "${binutils_static_args[@]}"

# 静态构建时先跑完子目录 configure (不带 -all-static, 否则 gcc 无法识别该选项)
if [[ "$STATIC_BUILD" == true ]]; then
    build_step "configure-host" "${LOG_DIR_BINUTILS}" make -j${JOBS} configure-host
fi

build_step "build" "${LOG_DIR_BINUTILS}" \
    make -j${JOBS} "${binutils_make_args[@]}"

build_step "install" "${LOG_DIR_BINUTILS}" \
    make install-strip "${binutils_make_args[@]}"

# 准备 GCC 源码并下载依赖库
step "==== 准备 GCC 源码 ==="
cd "$SRC_DIR_GCC" || error "无法进入构建目录"
# 下载 GMP/MPFR/MPC 等依赖（放入 gcc/ 目录）
if [[ ! -f "prereq_done" ]]; then
    build_step "gcc_download_prerequisites" "${LOG_DIR_GCC_INITIAL}" "${SCRIPT_DIR}/prepare-gcc.sh"
    info "GCC 依赖下载完成 (日志: $LOG_DIR_GCC_INITIAL)"
    touch prereq_done
fi

# 初始GCC构建（仅支持C语言）
step "=== 初始GCC构建 ==="
mkdir -p "$BUILD_DIR_GCC_INITIAL"
cd "$BUILD_DIR_GCC_INITIAL" || error "无法进入构建目录"

build_step "configure" "${LOG_DIR_GCC_INITIAL}" \
    "${gcc_configure_env[@]}" \
    "$SRC_DIR_GCC/configure" \
    --target="$TARGET" \
    --prefix="$INSTALL_DIR" \
    --disable-multilib \
    --disable-bootstrap \
    --enable-checking=release \
    --enable-languages=c \
    --without-headers \
    --with-newlib \
    --disable-nls \
    --disable-shared \
    --disable-threads \
    --disable-libatomic \
    --disable-libgomp \
    --disable-libquadmath \
    --disable-libssp \
    --disable-libvtv \
    --disable-libstdcxx \
    --disable-werror \
    "${gcc_static_args[@]}"

build_step "build" "${LOG_DIR_GCC_INITIAL}" \
    make -j${JOBS}

build_step "install" "${LOG_DIR_GCC_INITIAL}" \
    make install-strip

# 准备Linux头文件
step "=== 准备Linux头文件 ==="
mkdir -p "$BUILD_DIR_LINUX_HEADERS"
build_step "headers" "${LOG_DIR_GLIBC}" \
    make -C "$SRC_DIR_LINUX" O="$BUILD_DIR_LINUX_HEADERS" \
    HOSTCC="$HOSTCC" HOSTCXX="$HOSTCXX" \
    ARCH="${CROSS_KERNEL_NAME}" INSTALL_HDR_PATH="${INSTALL_DIR}/${TARGET}/usr" headers_install

# 构建 C 库（glibc 或 musl）
if [[ "$LIBC" == "glibc" ]]; then
    # 构建glibc
    step "=== 构建 glibc ==="
    mkdir -p "$BUILD_DIR_GLIBC"
    cd "$BUILD_DIR_GLIBC" || error "无法进入构建目录"

    build_step  "configure" "${LOG_DIR_GLIBC}" \
        env CC="${INSTALL_DIR}/bin/${TARGET}-gcc" \
        CXX="${INSTALL_DIR}/bin/${TARGET}-g++" \
        BUILD_CC="$BUILD_CC" \
        "$SRC_DIR_GLIBC/configure" \
        --build="$($BUILD_CC -dumpmachine)" \
        --host="$TARGET" \
        --target="$TARGET" \
        --prefix="/usr" \
        --exec-prefix="/usr" \
        --with-headers="${INSTALL_DIR}/${TARGET}/usr/include" \
        --with-binutils="${INSTALL_DIR}/$TARGET/bin" \
        --disable-multilib \
        --without-selinux \
        --disable-werror \
        libc_cv_forced_unwind=yes "${glibc_extra_args[@]}"

    build_step "build" "${LOG_DIR_GLIBC}" \
        make -j${JOBS}

    build_step "install" "${LOG_DIR_GLIBC}" \
        make install DESTDIR="${INSTALL_DIR}/${TARGET}"
else
    step "=== 构建 musl ==="
    mkdir -p "$BUILD_DIR_MUSL"
    cd "$BUILD_DIR_MUSL" || error "无法进入构建目录"

# remove arch specified string optimization
rm -rf "$SRC_DIR_MUSL/src/string/"*/
cat > "$SRC_DIR_MUSL/src/stdio/sprintf.c" <<'EOF'
#define _GNU_SOURCE
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

int sprintf(char *s, const char *fmt, ...)
{
	char *buf = NULL;
	size_t len = 0;

	/* Preserve the caller's errno for the %m conversion. */
	int entry_errno = errno;
	FILE *f = open_memstream(&buf, &len);
	if (!f) return -1;
	errno = entry_errno;

	/* Format once into a growing buffer before writing to s. */
	va_list ap;
	va_start(ap, fmt);
	int ret = vfprintf(f, fmt, ap);
	va_end(ap);

	int saved_errno = errno;
	/* Closing the stream flushes output and finalizes buf and len. */
	if (fclose(f) != 0 && ret >= 0) {
		ret = -1;
		saved_errno = errno;
	}
	/* Copy the terminator and any embedded NUL bytes on success. */
	if (ret >= 0) memcpy(s, buf, len + 1);

	free(buf);
	errno = saved_errno;
	return ret;
}
EOF

    build_step  "configure" "${LOG_DIR_MUSL}" \
        env CC="${INSTALL_DIR}/bin/${TARGET}-gcc" \
        CXX="${INSTALL_DIR}/bin/${TARGET}-g++" \
        CROSS_COMPILE="${INSTALL_DIR}/bin/${TARGET}-" \
        "$SRC_DIR_MUSL/configure" \
        --build="$($BUILD_CC -dumpmachine)" \
        --host="$TARGET" \
        --target="$TARGET" \
        --prefix="/usr" \
        --exec-prefix="/usr" "${musl_extra_args[@]}"

    build_step "build" "${LOG_DIR_MUSL}" \
        make -j${JOBS}

    build_step "install" "${LOG_DIR_MUSL}" \
        make install DESTDIR="${INSTALL_DIR}/${TARGET}"

cat > "${INSTALL_DIR}/${TARGET}/usr/include/execinfo.h" <<EOF
#ifndef _EXECINFO_H
#define _EXECINFO_H 1

static inline int backtrace (void **__array, int __size) {return 0;}
static inline char **backtrace_symbols (void *const *__array, int __size) {return (char**)0;}
static inline void backtrace_symbols_fd (void *const *__array, int __size, int __fd) {}
#endif /* execinfo.h  */
EOF

fi

# 完整GCC构建（包含C/C++）
step "=== 完整GCC构建 ==="
mkdir -p "$BUILD_DIR_GCC_FINAL"
cd "$BUILD_DIR_GCC_FINAL" || error "无法进入构建目录"

# same host and target problem workaround, but c++ not working
# --with-cross-host="$(gcc -dumpmachine)"

build_step "configure" "${LOG_DIR_GCC_FINAL}" \
    "${gcc_configure_env[@]}" \
    "$SRC_DIR_GCC/configure" \
    --target="$TARGET" \
    --prefix="$INSTALL_DIR" \
    --disable-multilib \
    --disable-bootstrap \
    --enable-checking=release \
    --enable-languages=c,c++,fortran,lto \
    --with-sysroot="${INSTALL_DIR}/${TARGET}" \
    --with-build-sysroot="${INSTALL_DIR}/${TARGET}" \
    --enable-threads=posix \
    --enable-shared \
    --disable-nls \
    --disable-gprofng \
    --disable-werror \
    "${gcc_static_args[@]}" \
    "${gcc_extra_args[@]}"

build_step "build" "${LOG_DIR_GCC_FINAL}" \
    make -j${JOBS}

build_step "install" "${LOG_DIR_GCC_FINAL}" \
    make install-strip-host install-target

# 完成输出
ok "=== 构建完成 ==="
echo -e "交叉编译器路径: ${GREEN}${INSTALL_DIR}/bin${NC}"
echo -e "系统根目录: ${GREEN}${INSTALL_DIR}/${TARGET}${NC}"
echo -e "日志目录: ${GREEN}${LOG_DIR}${NC}"

# 在 GCC 完整安装后，查找 ${INSTALL_DIR}/lib* 下是否存在 libgcc_s.so
# 若找到，则在目标 sysroot 下创建到该 lib 目录的相对符号链接（带安全检查）
step "=== 链接 libgcc_s.so 所在的 lib 目录到目标 sysroot ==="
for libdir in "${INSTALL_DIR}"/lib*; do
    # 只处理存在且为目录的条目
    if [[ ! -d "${libdir}" ]]; then
        continue
    fi

    # 检查目录中是否存在 libgcc_s.so 或其版本化文件
    if compgen -G "${libdir}/libgcc_s.so*" > /dev/null; then
        libbase="$(basename "${libdir}")"
        linkpath="${TARGET_SYSROOT}/${libbase}"

        # 如果目标已经存在，跳过以免覆盖
        if [[ -e "${linkpath}" ]]; then
            info "目标已存在，跳过: ${linkpath}"
            continue
        fi

        # 避免对位于目标 sysroot 内的目录创建环状链接
        case "${libdir}" in
            "${TARGET_SYSROOT}"/*)
                warn "lib 目录在目标 sysroot 内，跳过: ${libdir}"
                continue
                ;;
        esac

        # 仅使用 ln 的 -r 选项创建相对符号链接（不考虑不支持的回退情况）
        if ln -sr "${libdir}" "${linkpath}"; then
            ok "已创建相对符号链接: ${linkpath} -> (relative to) ${libdir} (via ln -r)"
        else
            error "使用 ln -r 创建相对符号链接失败: ${libdir} -> ${linkpath}"
        fi
    fi
done

# 静态链接校验：确认关键可执行文件不再依赖动态库
if [[ "$STATIC_BUILD" == true ]]; then
    libexec_dir="$(dirname "$("${INSTALL_DIR}/bin/${TARGET}-gcc" -print-prog-name=cc1 2>/dev/null || true)")"
    verify_static_binaries \
        "${INSTALL_DIR}/bin/${TARGET}-as" "${INSTALL_DIR}/bin/${TARGET}-ld" \
        "${INSTALL_DIR}/bin/${TARGET}-ar" "${INSTALL_DIR}/bin/${TARGET}-objdump" \
        "${INSTALL_DIR}/bin/${TARGET}-gcc" "${INSTALL_DIR}/bin/${TARGET}-g++" \
        "${INSTALL_DIR}/bin/${TARGET}-gfortran" \
        "${INSTALL_DIR}/bin/${TARGET}-gdb" \
        "${libexec_dir}/cc1" "${libexec_dir}/cc1plus" "${libexec_dir}/f951" || true
fi

# 构建后处理
clean_build_dir "$BUILD_DIR" "$LOG_DIR" "$CLEAN_BUILD"
archive_toolchain "$INSTALL_DIR" "$ARCHIVE_RESULT"
