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
# 默认配置
# ---------------------------------------------------------------------------
# 组件版本默认值来自 versions.env (由 lib.sh 加载)，可用环境变量或命令行覆盖
# MIRROR 默认值由 lib.sh 提供，可通过 --mirror 覆盖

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
IMAGE_ONLY=false
CLEAN_BUILD=false

usage() {
    cat <<EOF
用法: $(basename "$0") --arch ARCH [选项]

交叉编译 Linux 内核

  --arch            目标架构 (例如: riscv64, aarch64, x86_64)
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
  --defconfig       使用指定的内核 config 文件 (复制为 .config 后 make olddefconfig)
                    默认使用 defconfig + kvm_guest.config
                    x86_64/aarch64/riscv64/loongarch64 的默认配置还内建 VirtIO、NVMe、
                    USB 存储、光驱、E1000/E1000E、虚拟网络、VFAT、exFAT、ISO9660 等，
                    并提供 /proc/config.gz
                    x86_64 时无论哪种配置都会强制启用 CONFIG_PVH (vmlinux 可直接被 QEMU 加载)
  --output          输出目录 (默认: <work-dir>/kernel-<arch>)
  --image-only      只构建启动镜像及 vmlinux、config、System.map，跳过模块构建和安装
  --mirror          下载镜像源 (默认: ${MIRROR})
  -j,--jobs         并行编译线程数 (默认: ${JOBS})
  --clean           构建完成后删除构建目录和日志目录
  -h,--help         显示帮助

示例:
  $(basename "$0") --arch riscv64 --toolchain-dir ./cross-riscv64-linux-gnu --target riscv64-linux-gnu
  $(basename "$0") --arch riscv64 --cross-compile riscv64-linux-gnu- --src-dir ./downloads/linux-7.1.1
  $(basename "$0") --arch riscv64 --linux-ver git:v6.12 --cross-compile riscv64-linux-gnu-
  $(basename "$0") --arch riscv64 --cross-compile riscv64-linux-gnu- --image-only --defconfig configs/kernel/riscv64_qemu_virt_min_defconfig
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
        --image-only)     IMAGE_ONLY=true; shift;;
        --mirror)         require_option_value "$@"; MIRROR="$2"; shift 2;;
        -j|--jobs)        require_option_value "$@"; require_positive_integer "$1" "$2"; JOBS="$2"; shift 2;;
        --clean)          CLEAN_BUILD=true; shift;;
        -h|--help)        usage;;
        *)                error "未知选项: $1"; usage;;
    esac
done

require_positive_integer "构建线程数" "$JOBS"

[[ -n "$ARCH" ]] || error "--arch 参数为必需"
if [[ -n "$TOOLCHAIN_DIR" || -n "$TARGET" ]]; then
    [[ -z "$CROSS_COMPILE" ]] || error "--cross-compile 与 --toolchain-dir/--target 不能同时使用"
    [[ -n "$TOOLCHAIN_DIR" && -n "$TARGET" ]] || error "--toolchain-dir 和 --target 必须同时使用"
    [[ "${TARGET%%-*}" == "$ARCH" ]] || error "--target 与 --arch 不匹配: $TARGET / $ARCH"
    [[ -d "$TOOLCHAIN_DIR/bin" ]] || error "工具链 bin 目录不存在: $TOOLCHAIN_DIR/bin"
    TOOLCHAIN_DIR="$(cd "$TOOLCHAIN_DIR" && pwd -P)"
    CROSS_COMPILE="$TOOLCHAIN_DIR/bin/$TARGET-"
fi
[[ -n "$CROSS_COMPILE" ]] || error "必须指定 --cross-compile 或 --toolchain-dir/--target"

if [[ -n "$DEFCONFIG" ]]; then
    [[ -f "$DEFCONFIG" ]] || error "指定的内核 config 文件不存在: $DEFCONFIG"
    DEFCONFIG=$(realpath "$DEFCONFIG")
fi

# ---------------------------------------------------------------------------
# 架构映射 (用户 ARCH -> 内核 ARCH)
# ---------------------------------------------------------------------------
case "$ARCH" in
    riscv64|riscv32) KERNEL_ARCH="riscv" ;;
    aarch64)         KERNEL_ARCH="arm64" ;;
    arm)             KERNEL_ARCH="arm"   ;;
    x86_64|i686)     KERNEL_ARCH="x86"   ;;
    loongarch64|loongarch32) KERNEL_ARCH="loongarch" ;;
    mips*)           KERNEL_ARCH="mips"  ;;
    *)               KERNEL_ARCH="$ARCH" ;;
esac

# ---------------------------------------------------------------------------
# 工具链设置
# ---------------------------------------------------------------------------
if [[ "$CROSS_COMPILE" == */* ]]; then
    CROSS_COMPILE=$(realpath "$CROSS_COMPILE")
    TOOLCHAIN_BIN="$(dirname "$CROSS_COMPILE")"
    export PATH="$TOOLCHAIN_BIN:$PATH"
    info "已将 $TOOLCHAIN_BIN 加入 PATH"
fi

if ! command -v "${CROSS_COMPILE}gcc" &>/dev/null; then
    error "无法找到交叉编译器 ${CROSS_COMPILE}gcc，请检查 --cross-compile 参数"
fi

# ---------------------------------------------------------------------------
# 目录设置
# ---------------------------------------------------------------------------
canonicalize_dirs WORK_DIR
DOWNLOAD_DIR="${DOWNLOAD_DIR:-${WORK_DIR}/downloads}"
BUILD_DIR="${BUILD_DIR:-${WORK_DIR}/build-kernel-${ARCH}}"
LOG_DIR="${LOG_DIR:-${WORK_DIR}/logs-kernel-${ARCH}}"
OUTPUT_DIR="${OUTPUT_DIR:-${WORK_DIR}/kernel-${ARCH}}"

canonicalize_dirs DOWNLOAD_DIR BUILD_DIR LOG_DIR OUTPUT_DIR

info "ARCH=$ARCH (KERNEL_ARCH=$KERNEL_ARCH)"
info "CROSS_COMPILE=$CROSS_COMPILE"
info "Linux 版本: $LINUX_VER"
info "内核配置: ${DEFCONFIG:-defconfig + kvm_guest.config}"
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
    git_clone "https://${MIRROR}/git/linux.git" "$SRC_DIR" 1 "$_GIT_REF"
else
    step "=== 下载 Linux 内核源码 ==="
    LINUX_MAJOR_VER="${LINUX_VER%%.*}"
    LINUX_URL="https://${MIRROR}/kernel/v${LINUX_MAJOR_VER}.x/linux-${LINUX_VER}.tar.xz"
    ARCHIVE_FILE="$DOWNLOAD_DIR/linux-${LINUX_VER}.tar.xz"
    download "$LINUX_URL" "$ARCHIVE_FILE"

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
step "=== 配置内核 ==="
assert_safe_to_delete "$BUILD_DIR"
rm -rf "$BUILD_DIR" && mkdir -p "$BUILD_DIR"

info "工作目录: $SRC_DIR"

if [[ -n "$DEFCONFIG" ]]; then
    # 自定义 config: 复制为 .config 后用 olddefconfig 补齐缺省项 (不改动内核源码树)
    info "使用自定义内核配置: $DEFCONFIG"
    cp "$DEFCONFIG" "$BUILD_DIR/.config"
    build_step "kernel_olddefconfig" "$LOG_DIR" \
        make -C "$SRC_DIR" O="$BUILD_DIR" \
        ARCH="$KERNEL_ARCH" CROSS_COMPILE="$CROSS_COMPILE" olddefconfig
else
    info "生成 defconfig (ARCH=$KERNEL_ARCH CROSS_COMPILE=$CROSS_COMPILE)"
    build_step "kernel_defconfig" "$LOG_DIR" \
        make -C "$SRC_DIR" O="$BUILD_DIR" \
        ARCH="$KERNEL_ARCH" CROSS_COMPILE="$CROSS_COMPILE" defconfig

    info "合并 kvm_guest.config 片段"
    build_step "kernel_kvm_guest_config" "$LOG_DIR" \
        make -C "$SRC_DIR" O="$BUILD_DIR" \
        ARCH="$KERNEL_ARCH" CROSS_COMPILE="$CROSS_COMPILE" kvm_guest.config

    case "$ARCH" in
        x86_64|aarch64|riscv64|loongarch64)
            standard_builtin=(
                BLK_DEV_SR ISO9660_FS JOLIET ZISOFS
                USB_SUPPORT USB USB_STORAGE USB_UAS EXFAT_FS
                ETHERNET NET_VENDOR_INTEL E1000 E1000E
                VETH BRIDGE VLAN_8021Q INET_DIAG INET_TCP_DIAG
                PVPANIC PVPANIC_PCI
                PCIEPORTBUS HOTPLUG_PCI HOTPLUG_PCI_PCIE
            )
            configure_kernel_builtins "$SRC_DIR" "$BUILD_DIR" "$KERNEL_ARCH" "$CROSS_COMPILE" "$LOG_DIR" \
                "${standard_builtin[@]}"
            ;;
    esac
fi

# x86: 强制启用 CONFIG_PVH (依赖 HYPERVISOR_GUEST), 使 QEMU -kernel 可直接加载 vmlinux
# 对任何配置来源 (defconfig / --defconfig) 都生效
if [[ "$KERNEL_ARCH" == "x86" ]]; then
    info "x86: 启用 CONFIG_HYPERVISOR_GUEST + CONFIG_PVH"
    "$SRC_DIR/scripts/config" --file "$BUILD_DIR/.config" \
        -e HYPERVISOR_GUEST -e PVH
    build_step "kernel_olddefconfig_pvh" "$LOG_DIR" \
        make -C "$SRC_DIR" O="$BUILD_DIR" \
        ARCH="$KERNEL_ARCH" CROSS_COMPILE="$CROSS_COMPILE" olddefconfig
    grep -q '^CONFIG_PVH=y' "$BUILD_DIR/.config" \
        || error "CONFIG_PVH 启用失败, 请检查 .config 依赖 (HYPERVISOR_GUEST)"
    ok "CONFIG_PVH=y 已启用"
fi

# ---------------------------------------------------------------------------
# 阶段 3: 编译内核
# ---------------------------------------------------------------------------
step "=== 编译内核 ==="
info "工作目录: $BUILD_DIR"
# 显式指定镜像目标，保留 CONFIG_MODULES 和已有的模块配置。
make_targets=()
boot_images=(Image Image.gz bzImage zImage)
if $IMAGE_ONLY; then
    image=$(kernel_image_name "$ARCH")
    make_targets=("$image")
    boot_images=()
    if [[ "$image" != vmlinux ]]; then
        boot_images=("$image")
    fi
fi
build_step "kernel_build" "$LOG_DIR" \
    make -C "$SRC_DIR" O="$BUILD_DIR" -j"${JOBS}" \
    ARCH="$KERNEL_ARCH" CROSS_COMPILE="$CROSS_COMPILE" "${make_targets[@]}"

# ---------------------------------------------------------------------------
# 阶段 4: 安装模块与复制产物
# ---------------------------------------------------------------------------
if $IMAGE_ONLY; then
    info "仅构建镜像，跳过 modules_install"
elif grep -q '^CONFIG_MODULES=y' "$BUILD_DIR/.config"; then
    step "=== 安装模块 ==="
    info "安装模块到: $OUTPUT_DIR"
    build_step "kernel_modules_install" "$LOG_DIR" \
        make -C "$SRC_DIR" O="$BUILD_DIR" modules_install \
        ARCH="$KERNEL_ARCH" CROSS_COMPILE="$CROSS_COMPILE" \
        INSTALL_MOD_PATH="$OUTPUT_DIR"
else
    info "内核未启用模块 (CONFIG_MODULES 未开启)，跳过 modules_install"
fi

step "=== 复制内核镜像 ==="
BOOT_DIR="$BUILD_DIR/arch/$KERNEL_ARCH/boot"
if $IMAGE_ONLY; then
    for f in "$BUILD_DIR/"{vmlinux,.config,System.map}; do
        [[ -s "$f" ]] || error "缺少内核产物: $f"
    done
fi
# 复制 vmlinux
if [[ -f "$BUILD_DIR/vmlinux" ]]; then
    cp "$BUILD_DIR/vmlinux" "$OUTPUT_DIR/"
    info "已复制: vmlinux"
fi

# 复制架构特定的 Image
for img in "${boot_images[@]}"; do
    if [[ -f "$BOOT_DIR/$img" ]]; then
        cp "$BOOT_DIR/$img" "$OUTPUT_DIR/"
        info "已复制: $img"
    elif $IMAGE_ONLY; then
        error "缺少启动镜像: $BOOT_DIR/$img"
    fi
done

# 复制 .config 与 System.map (便于复现构建与符号调试)
if [[ -f "$BUILD_DIR/.config" ]]; then
    cp "$BUILD_DIR/.config" "$OUTPUT_DIR/config"
    info "已复制: config"
fi
if [[ -f "$BUILD_DIR/System.map" ]]; then
    cp "$BUILD_DIR/System.map" "$OUTPUT_DIR/System.map"
    info "已复制: System.map"
fi

# ---------------------------------------------------------------------------
# 输出产物信息
# ---------------------------------------------------------------------------
OUTPUT_DIR=$(realpath "$OUTPUT_DIR")
ok "Linux ${LINUX_VER} 交叉编译完成！"
info "产物目录: $OUTPUT_DIR"

if [[ -f "$OUTPUT_DIR/vmlinux" ]]; then
    info "$(file "$OUTPUT_DIR/vmlinux")"
fi

echo -e "内核产物:"
for f in vmlinux "${boot_images[@]}" config System.map; do
    if [[ -f "$OUTPUT_DIR/$f" ]]; then
        echo -e "  ${GREEN}$(ls -lh "$OUTPUT_DIR/$f")${NC}"
    fi
done

# 构建后处理
clean_build_dir "$BUILD_DIR" "$LOG_DIR" "$CLEAN_BUILD"
