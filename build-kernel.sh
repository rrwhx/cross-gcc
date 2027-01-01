#!/usr/bin/env bash
# 交叉编译 Linux 内核，标准配置内建常用设备驱动和文件系统。
set -euo pipefail

if command -v readlink >/dev/null 2>&1; then
    SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
else
    SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/$(basename "${BASH_SOURCE[0]}")"
fi
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"

source "$SCRIPT_DIR/lib.sh"

setup_error_trap

# ---------------------------------------------------------------------------
# 参数解析
# ---------------------------------------------------------------------------
ARCH=""
CROSS_COMPILE=""
TOOLCHAIN_DIR=""
TARGET=""
WORK_DIR=$(pwd)
DOWNLOAD_DIR=""
BUILD_DIR=""
LOG_DIR=""
SRC_DIR=""
DEFCONFIG=""
OUTPUT_DIR=""
BUILD_MODE=full
profile=standard
CLEAN_BUILD=false

set_build_mode() {
    [[ "$BUILD_MODE" == full || "$BUILD_MODE" == "$1" ]] || error "--image-only、--with-headers 和 --config-only 只能选择一项"
    BUILD_MODE="$1"
}

usage() {
    cat <<EOF
用法: $(basename "$0") --arch ARCH [选项]

交叉编译 Linux 内核

  --arch            目标架构 (例如: riscv64, aarch64, i686, x86_64)
  --toolchain-dir   工具链根目录，与 --target 同时使用 (含 bin/<target>-gcc)
  --target          工具链目标三元组 (例如: riscv64-linux-gnu)
  --cross-compile   交叉编译前缀，与 --toolchain-dir/--target 二选一
                    (例如: riscv64-linux-gnu- 或 /path/to/bin/riscv64-linux-gnu-)
  --work-dir        工作目录前缀 (默认: 当前目录)
  --download-dir    源码下载目录 (默认: <work-dir>/downloads)
  --build-dir       构建目录 (默认: <work-dir>/build-kernel-ARCH)
  --log-dir         日志目录 (默认: <work-dir>/logs-kernel-ARCH)
  --linux-ver       Linux 内核版本 (默认: ${LINUX_VER}, 支持 git[:REF])
  --src-dir         已有 Linux 源码树根目录 (含顶层 Makefile，跳过下载/解压)
  --mini            按当前 Linux 源码生成最小配置，只构建镜像和调试文件
                    默认构建、日志和输出目录中的 kernel-ARCH 改为 kernel-min-ARCH
                    与 --defconfig、--with-headers 互斥
  --defconfig       使用指定的内核 config 文件 (复制为 .config 后 make olddefconfig)
                    默认使用 defconfig + kvm_guest.config
                    i686 使用 i386_defconfig，x86_64 使用 x86_64_defconfig
                    i686/x86_64/aarch64/riscv64/loongarch64 的默认配置还内建 VirtIO、NVMe、
                    USB 存储、光驱、E1000/E1000E、虚拟网络、nftables、BPF、设备映射器、
                    VFAT、exFAT、ISO9660、Btrfs、XFS、F2FS、NFS、CIFS 等，并提供 /proc/config.gz
                    标准配置还内建 KVM、VFIO PCI、IOMMUFD、vhost-net 和 vhost-vsock，64 位另启用 NUMA
                    透明大页默认 madvise，关闭 Xen 和 DWARF 调试信息
                    i686 和 x86_64 无论哪种配置都会强制启用 CONFIG_PVH
  --output          输出目录 (默认: <work-dir>/kernel-<arch>)
  --config-only     只导出 config 和精简的 defconfig 到输出目录，不编译内核
  --image-only      只构建启动镜像及 vmlinux、config、System.map，跳过模块构建和安装
  --with-headers    构建启动镜像和未压缩的 .ko 模块，另在输出目录的 build/ 下生成外部模块开发环境
                    需启用 CONFIG_MODULES，与 --image-only 互斥
  --mirror          首选镜像站域名 (默认按 CN 选择)
  -j,--jobs         并行编译线程数 (默认: ${JOBS})
  --clean           构建完成后删除构建目录和日志目录
  -h,--help         显示帮助

示例:
  $(basename "$0") --arch riscv64 --toolchain-dir ./cross-riscv64-linux-gnu --target riscv64-linux-gnu
  $(basename "$0") --arch riscv64 --cross-compile riscv64-linux-gnu- --src-dir ./downloads/linux-7.1.1
  $(basename "$0") --arch riscv64 --linux-ver git:v6.12 --cross-compile riscv64-linux-gnu-
  $(basename "$0") --arch riscv64 --cross-compile riscv64-linux-gnu- --mini
EOF
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch)           require_option_value "$@"; ARCH="$2"; shift 2;;
        --cross-compile)  require_option_value "$@"; CROSS_COMPILE="$2"; shift 2;;
        --toolchain-dir)  require_option_value "$@"; TOOLCHAIN_DIR="$2"; shift 2;;
        --target)         require_option_value "$@"; TARGET="$2"; shift 2;;
        --work-dir)       require_option_value "$@"; WORK_DIR="$2"; shift 2;;
        --download-dir)   require_option_value "$@"; DOWNLOAD_DIR="$2"; shift 2;;
        --build-dir)      require_option_value "$@"; BUILD_DIR="$2"; shift 2;;
        --log-dir)        require_option_value "$@"; LOG_DIR="$2"; shift 2;;
        --linux-ver)      require_option_value "$@"; LINUX_VER="$2"; shift 2;;
        --src-dir)        require_option_value "$@"; SRC_DIR="$2"; shift 2;;
        --defconfig)      require_option_value "$@"; DEFCONFIG="$2"; shift 2;;
        --output)         require_option_value "$@"; OUTPUT_DIR="$2"; shift 2;;
        --mini)           profile=mini; shift;;
        --config-only)    set_build_mode config; shift;;
        --image-only)     set_build_mode image; shift;;
        --with-headers)   set_build_mode headers; shift;;
        --mirror)         require_option_value "$@"; MIRROR="$2"; shift 2;;
        -j|--jobs)        require_option_value "$@"; require_positive_integer "$1" "$2"; JOBS="$2"; shift 2;;
        --clean)          CLEAN_BUILD=true; shift;;
        -h|--help)        usage;;
        *)                error "未知选项: $1"; usage;;
    esac
done

require_positive_integer "构建线程数" "$JOBS"

[[ -n "$ARCH" ]] || error "--arch 参数为必需"
kernel_name="kernel-$ARCH"
if [[ $profile == mini ]]; then
    [[ -z $DEFCONFIG ]] || error "--mini 与 --defconfig 不能同时使用"
    [[ $BUILD_MODE != headers ]] || error "--mini 与 --with-headers 不能同时使用"
    case $ARCH in
        riscv64|aarch64|i686|x86_64|loongarch64) ;;
        *) error "不支持的最小内核架构: $ARCH" ;;
    esac
    if [[ $BUILD_MODE == full ]]; then BUILD_MODE=image; fi
    kernel_name="kernel-min-$ARCH"
fi
resolve_cross_compile CROSS_COMPILE "$ARCH" "$TOOLCHAIN_DIR" "$TARGET"

if [[ -n "$DEFCONFIG" ]]; then
    [[ -f "$DEFCONFIG" ]] || error "指定的内核 config 文件不存在: $DEFCONFIG"
    DEFCONFIG=$(realpath "$DEFCONFIG")
fi

# ---------------------------------------------------------------------------
# 工具链设置
# ---------------------------------------------------------------------------
KERNEL_ARCH=$(kernel_arch_name "$ARCH")
defconfig_target=$(kernel_defconfig_target "$ARCH")
if [[ $CROSS_COMPILE == */* ]]; then
    export PATH="${CROSS_COMPILE%/*}:$PATH"
fi

# ---------------------------------------------------------------------------
# 目录设置
# ---------------------------------------------------------------------------
canonicalize_dirs WORK_DIR
DOWNLOAD_DIR="${DOWNLOAD_DIR:-${WORK_DIR}/downloads}"
BUILD_DIR="${BUILD_DIR:-${WORK_DIR}/build-$kernel_name}"
LOG_DIR="${LOG_DIR:-${WORK_DIR}/logs-$kernel_name}"
OUTPUT_DIR="${OUTPUT_DIR:-${WORK_DIR}/$kernel_name}"

canonicalize_dirs DOWNLOAD_DIR BUILD_DIR LOG_DIR OUTPUT_DIR

info "ARCH=$ARCH (KERNEL_ARCH=$KERNEL_ARCH)"
info "CROSS_COMPILE=$CROSS_COMPILE"
info "Linux 版本: $LINUX_VER"
info "内核配置: ${DEFCONFIG:-$defconfig_target ($profile)}"
info "构建目录: $BUILD_DIR"
info "日志目录: $LOG_DIR"
info "输出目录: $OUTPUT_DIR"

# ---------------------------------------------------------------------------
# 阶段 1: 获取内核源码
# ---------------------------------------------------------------------------
if [[ -n "$SRC_DIR" ]]; then
    SRC_DIR=$(realpath "$SRC_DIR")
    if [[ ! -d "$SRC_DIR" ]]; then
        error "指定的内核源码目录不存在: $SRC_DIR"
    fi
    info "使用已有内核源码: $SRC_DIR"
elif [[ "$LINUX_VER" == git* ]]; then
    step "=== 克隆 Linux 内核源码 ==="
    SRC_DIR="$DOWNLOAD_DIR/linux"
    parse_git_ver "$LINUX_VER"
    git_clone "https://${MIRROR:-$DEFAULT_MIRROR}/git/linux.git" "$SRC_DIR" 1 "$_GIT_REF"
else
    step "=== 下载 Linux 内核源码 ==="
    LINUX_MAJOR_VER="${LINUX_VER%%.*}"
    ARCHIVE_FILE="$DOWNLOAD_DIR/linux-${LINUX_VER}.tar.xz"
    download_mirrored kernel "v${LINUX_MAJOR_VER}.x/linux-${LINUX_VER}.tar.xz" "$ARCHIVE_FILE"

    step "=== 解压源码 ==="
    SRC_DIR="$DOWNLOAD_DIR/linux-${LINUX_VER}"
    if [[ ! -d "$SRC_DIR" ]]; then
        info "解压: linux-${LINUX_VER}.tar.xz"
        extract_source_archive "$ARCHIVE_FILE" "$SRC_DIR"
    else
        info "源码目录已存在，跳过解压"
    fi
fi

# ---------------------------------------------------------------------------
# 阶段 2: 配置内核
# ---------------------------------------------------------------------------
if [[ "$BUILD_MODE" == headers ]]; then
    [[ -x "$SRC_DIR/scripts/package/install-extmod-build" ]] \
        || error "该版本 Linux 缺少 scripts/package/install-extmod-build"
    [[ ! -e "$OUTPUT_DIR/build" && ! -L "$OUTPUT_DIR/build" ]] \
        || error "开发目录已存在，请指定新的 --output 目录: $OUTPUT_DIR/build"
fi
step "=== 配置内核 ==="
assert_safe_to_delete "$BUILD_DIR"
rm -rf "$BUILD_DIR" && mkdir -p "$BUILD_DIR"

info "工作目录: $SRC_DIR"
make_cmd=("${MAKE:-make}" -C "$SRC_DIR" O="$BUILD_DIR" ARCH="$KERNEL_ARCH" CROSS_COMPILE="$CROSS_COMPILE")

if [[ -n "$DEFCONFIG" ]]; then
    # 自定义 config: 复制为 .config 后用 olddefconfig 补齐缺省项 (不改动内核源码树)
    info "使用自定义内核配置: $DEFCONFIG"
    cp "$DEFCONFIG" "$BUILD_DIR/.config"
    build_step "kernel_olddefconfig" "$LOG_DIR" "${make_cmd[@]}" olddefconfig
else
    info "生成 $defconfig_target (ARCH=$KERNEL_ARCH CROSS_COMPILE=$CROSS_COMPILE)"
    build_step "kernel_defconfig" "$LOG_DIR" "${make_cmd[@]}" "$defconfig_target"

    # 两套规则都只修改本次构建目录的 .config。
    config_cmd=("$SRC_DIR/scripts/config" --file "$BUILD_DIR/.config")
    source "$SCRIPT_DIR/configs/kernel/$profile.sh"
fi

# x86: 强制启用 CONFIG_PVH (依赖 HYPERVISOR_GUEST), 使 QEMU -kernel 可直接加载 vmlinux
# 对标准、最小和自定义配置都生效
if [[ "$KERNEL_ARCH" == "x86" ]]; then
    info "x86: 启用 CONFIG_HYPERVISOR_GUEST + CONFIG_PVH"
    "$SRC_DIR/scripts/config" --file "$BUILD_DIR/.config" \
        -e HYPERVISOR_GUEST -e PVH
    build_step "kernel_olddefconfig_pvh" "$LOG_DIR" "${make_cmd[@]}" olddefconfig
    case "$ARCH" in
        i686)   grep -qx 'CONFIG_X86_32=y' "$BUILD_DIR/.config" || error "i686 需要 32 位内核配置" ;;
        x86_64) grep -qx 'CONFIG_X86_64=y' "$BUILD_DIR/.config" || error "x86_64 需要 64 位内核配置" ;;
    esac
    grep -q '^CONFIG_PVH=y' "$BUILD_DIR/.config" \
        || error "CONFIG_PVH 启用失败, 请检查 .config 依赖 (HYPERVISOR_GUEST)"
    ok "CONFIG_PVH=y 已启用"
fi

if [[ $BUILD_MODE == config ]]; then
    build_step kernel_savedefconfig "$LOG_DIR" "${make_cmd[@]}" savedefconfig
    cp "$BUILD_DIR/.config" "$OUTPUT_DIR/config"
    cp "$BUILD_DIR/defconfig" "$OUTPUT_DIR/defconfig"
    ok "已导出内核配置: $OUTPUT_DIR/{config,defconfig}"
    clean_build_dir "$BUILD_DIR" "$LOG_DIR" "$CLEAN_BUILD"
    exit 0
fi

# ---------------------------------------------------------------------------
# 阶段 3: 编译内核
# ---------------------------------------------------------------------------
step "=== 编译内核 ==="
info "工作目录: $BUILD_DIR"
modules_enabled=false
grep -qx 'CONFIG_MODULES=y' "$BUILD_DIR/.config" && modules_enabled=true

# 完整构建使用默认目标，两个发布模式仅选取 QEMU 对应的镜像。
make_targets=()
install_args=(INSTALL_MOD_PATH="$OUTPUT_DIR")
boot_dir="$BUILD_DIR/arch/$KERNEL_ARCH/boot"
artifacts=("$BUILD_DIR/vmlinux")
if [[ "$BUILD_MODE" == full ]]; then
    artifacts+=("$boot_dir"/{Image,Image.gz,bzImage,zImage})
else
    image=$(kernel_image_name "$ARCH")
    make_targets=("$image")
    [[ "$image" == vmlinux ]] || artifacts+=("$boot_dir/$image")
fi
if [[ "$BUILD_MODE" == headers ]]; then
    $modules_enabled || error "--with-headers 需要 CONFIG_MODULES=y"
    make_targets+=(modules)
    # BusyBox 的精简版 modprobe 无法从 .ko.zst 解析依赖，只在安装时关闭压缩。
    install_args+=(CONFIG_MODULE_COMPRESS_ALL=)
fi
artifacts+=("$BUILD_DIR/.config" "$BUILD_DIR/System.map")
build_step "kernel_build" "$LOG_DIR" "${make_cmd[@]}" -j"$JOBS" "${make_targets[@]}"

# ---------------------------------------------------------------------------
# 阶段 4: 安装模块与复制产物
# ---------------------------------------------------------------------------
export_kernel_headers() (
    local module_dir
    step "=== 导出外部模块开发环境 ==="
    cd "$BUILD_DIR"
    [[ -s Module.symvers ]] || error "缺少模块符号表 Module.symvers"
    # 仅在打包时令 CC 与 HOSTCC 相同，避免用目标编译器重编 modpost 等宿主机工具。
    build_step "kernel_headers" "$LOG_DIR" \
        env srctree="$SRC_DIR" SRCARCH="$KERNEL_ARCH" CC=gcc HOSTCC=gcc \
        "$SRC_DIR/scripts/package/install-extmod-build" "$BUILD_DIR/headers"
    cp .config headers/
    # 去掉指向未打包的文档工具和临时构建目录的链接。
    if [[ -L headers/scripts/kernel-doc && ! -e headers/scripts/kernel-doc ]]; then
        unlink headers/scripts/kernel-doc
    fi
    module_dir="$OUTPUT_DIR/lib/modules/$(<include/config/kernel.release)"
    if [[ -L "$module_dir/build" ]]; then
        unlink "$module_dir/build"
    fi
    mv headers "$OUTPUT_DIR/build"
)

if [[ "$BUILD_MODE" == image ]]; then
    info "仅构建镜像，跳过 modules_install"
elif $modules_enabled; then
    step "=== 安装模块 ==="
    build_step "kernel_modules_install" "$LOG_DIR" "${make_cmd[@]}" -j"$JOBS" modules_install "${install_args[@]}"
    if [[ "$BUILD_MODE" == headers ]]; then
        export_kernel_headers
    fi
else
    info "内核未启用模块 (CONFIG_MODULES 未开启)，跳过 modules_install"
fi

step "=== 复制内核镜像和配置 ==="
for file in "${artifacts[@]}"; do
    if [[ "$BUILD_MODE" != full && ! -s "$file" ]]; then
        error "缺少内核产物: $file"
    fi
    [[ -f "$file" ]] || continue
    name=${file##*/}
    dest="$OUTPUT_DIR/${name#.}"
    cp "$file" "$dest"
    info "已复制: $(ls -lh "$dest")"
done

ok "Linux ${LINUX_VER} 交叉编译完成！"
info "产物目录: $OUTPUT_DIR"

if [[ -f "$OUTPUT_DIR/vmlinux" ]]; then
    info "$(file "$OUTPUT_DIR/vmlinux")"
fi

# 构建后处理
clean_build_dir "$BUILD_DIR" "$LOG_DIR" "$CLEAN_BUILD"
