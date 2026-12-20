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
CLEAN_BUILD=false

set_build_mode() {
    [[ "$BUILD_MODE" == full || "$BUILD_MODE" == "$1" ]] || error "--image-only 与 --with-headers 不能同时使用"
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
# 工具链设置
# ---------------------------------------------------------------------------
KERNEL_ARCH=$(kernel_arch_name "$ARCH")
defconfig_target=$(kernel_defconfig_target "$ARCH")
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
info "内核配置: ${DEFCONFIG:-$defconfig_target + kvm_guest.config}"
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
make_cmd=(make -C "$SRC_DIR" O="$BUILD_DIR" ARCH="$KERNEL_ARCH" CROSS_COMPILE="$CROSS_COMPILE")

if [[ -n "$DEFCONFIG" ]]; then
    # 自定义 config: 复制为 .config 后用 olddefconfig 补齐缺省项 (不改动内核源码树)
    info "使用自定义内核配置: $DEFCONFIG"
    cp "$DEFCONFIG" "$BUILD_DIR/.config"
    build_step "kernel_olddefconfig" "$LOG_DIR" "${make_cmd[@]}" olddefconfig
else
    info "生成 $defconfig_target (ARCH=$KERNEL_ARCH CROSS_COMPILE=$CROSS_COMPILE)"
    build_step "kernel_defconfig" "$LOG_DIR" "${make_cmd[@]}" "$defconfig_target"

    info "合并 kvm_guest.config 片段"
    build_step "kernel_kvm_guest_config" "$LOG_DIR" "${make_cmd[@]}" kvm_guest.config

    case "$ARCH" in
        i686|x86_64|aarch64|riscv64|loongarch64)
            standard_builtin=(
                BLK_DEV_SR ISO9660_FS JOLIET ZISOFS
                USB_SUPPORT USB USB_STORAGE USB_UAS EXFAT_FS
                ETHERNET NET_VENDOR_INTEL E1000 E1000E
                VETH BRIDGE VLAN_8021Q INET_DIAG INET_TCP_DIAG
                PVPANIC PVPANIC_PCI
                PCIEPORTBUS HOTPLUG_PCI HOTPLUG_PCI_PCIE

                # 命名空间、资源控制与文件访问监控
                CONFIGFS_FS SECURITYFS USER_NS MEMCG PSI CFS_BANDWIDTH
                BPF_SYSCALL BPF_JIT CGROUP_BPF
                FANOTIFY FANOTIFY_ACCESS_PERMISSIONS

                # 连接跟踪、NAT 与虚拟网络
                NETFILTER_ADVANCED NF_CONNTRACK NF_NAT
                NF_TABLES NF_TABLES_INET NFT_CT NFT_NAT NFT_MASQ
                NFT_REDIR NFT_REJECT NFT_LOG NFT_LIMIT
                NETFILTER_XTABLES NFT_COMPAT
                NETFILTER_XT_MATCH_ADDRTYPE NETFILTER_XT_MATCH_CONNTRACK
                NETFILTER_XT_MATCH_COMMENT NETFILTER_XT_MATCH_MULTIPORT
                NETFILTER_XT_TARGET_MASQUERADE
                BRIDGE_NETFILTER NET_SCH_FQ_CODEL VXLAN

                # 设备映射器、磁盘配额与文件系统
                MD BLK_DEV_DM DM_MULTIPATH
                DM_CRYPT CRYPTO_AES CRYPTO_XTS CRYPTO_SHA256
                DM_SNAPSHOT DM_THIN_PROVISIONING DM_VERITY DM_CACHE DM_RAID
                QUOTA TMPFS_QUOTA
                BTRFS_FS BTRFS_FS_POSIX_ACL XFS_FS XFS_POSIX_ACL
                F2FS_FS F2FS_FS_XATTR F2FS_FS_POSIX_ACL
                NFS_FS NFS_V3 NFS_V4 CIFS

                # KVM 宿主机和常用的 VirtIO 后端
                VIRTUALIZATION KVM VHOST_MENU VHOST_NET VHOST_VSOCK MACVLAN MACVTAP

                # 内存管理及标准包的调试信息策略
                TRANSPARENT_HUGEPAGE TRANSPARENT_HUGEPAGE_MADVISE
                KSM DEBUG_INFO_NONE

                # 进程及块设备 I/O 统计和限速
                TASKSTATS TASK_XACCT TASK_IO_ACCOUNTING TASK_DELAY_ACCT BLK_DEV_THROTTLING

                # 策略路由、网桥、连接跟踪和 UDP 诊断
                IP_ADVANCED_ROUTER IP_MULTIPLE_TABLES IPV6_MULTIPLE_TABLES
                BRIDGE_VLAN_FILTERING NF_CT_NETLINK NF_CONNTRACK_EVENTS NF_CONNTRACK_MARK
                NFT_FIB_IPV4 NFT_FIB_IPV6 NFT_FIB_INET INET_UDP_DIAG

                # PCI 直通和设备分配
                PCI_IOV PCIEAER IOMMU_SUPPORT IOMMUFD VFIO VFIO_PCI VFIO_DEVICE_CDEV
            )
            if [[ "$ARCH" == i686 ]]; then
                standard_builtin+=(M686)
            else
                standard_builtin+=(NUMA NUMA_BALANCING)
            fi
            # x86 和 arm64 另有传统的 VFIO Type1 后端。
            standard_disabled=(
                XEN KVM_XEN VFIO_NOIOMMU
                TRANSPARENT_HUGEPAGE_ALWAYS TRANSPARENT_HUGEPAGE_NEVER
                DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT DEBUG_INFO_DWARF4 DEBUG_INFO_DWARF5
            )
            case "$ARCH" in
                i686|x86_64)
                    standard_builtin+=(
                        KVM_INTEL KVM_AMD INTEL_IOMMU INTEL_IOMMU_DEFAULT_ON
                        VIRTIO_IOMMU VFIO_GROUP VFIO_CONTAINER
                    )
                    if [[ "$ARCH" == x86_64 ]]; then
                        standard_builtin+=(AMD_IOMMU IRQ_REMAP)
                    fi
                    ;;
                aarch64)
                    standard_builtin+=(ARM_SMMU ARM_SMMU_V3 VIRTIO_IOMMU VFIO_GROUP VFIO_CONTAINER)
                    ;;
                riscv64|loongarch64)
                    standard_disabled+=(VFIO_GROUP VFIO_CONTAINER)
                    if [[ "$ARCH" == riscv64 ]]; then
                        standard_builtin+=(RISCV_IOMMU)
                    fi
                    ;;
            esac

            # 先清除 defconfig 里的互斥选项，再统一运行 olddefconfig。
            disable_args=()
            for option in "${standard_disabled[@]}"; do
                disable_args+=(-d "$option")
            done
            "$SRC_DIR/scripts/config" --file "$BUILD_DIR/.config" "${disable_args[@]}"
            configure_kernel_builtins "$SRC_DIR" "$BUILD_DIR" "$KERNEL_ARCH" "$CROSS_COMPILE" "$LOG_DIR" \
                "${standard_builtin[@]}"
            for option in "${standard_disabled[@]}"; do
                if grep -Eq "^CONFIG_$option=[ym]$" "$BUILD_DIR/.config"; then
                    error "标准内核不应启用 CONFIG_$option"
                fi
            done
            ;;
    esac
fi

# x86: 强制启用 CONFIG_PVH (依赖 HYPERVISOR_GUEST), 使 QEMU -kernel 可直接加载 vmlinux
# 对任何配置来源 (defconfig / --defconfig) 都生效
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
