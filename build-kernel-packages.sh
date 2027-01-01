#!/usr/bin/env bash
# 同一架构的标准内核和最小内核共享一个 initramfs，分别使用独立的 O=。
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$repo/lib.sh"
ARCH=
CROSS_PREFIX=
toolchain=
work=$PWD
downloads=
out=$PWD
usage() {
    cat <<EOF
用法: build-kernel-packages.sh --arch ARCH [--cross-compile PREFIX | --toolchain-dir DIR] [选项]
  --arch ARCH             riscv64、aarch64、i686、x86_64、loongarch64
  --cross-compile PREFIX  交叉编译前缀（默认 <架构>-linux-gnu-）
  --toolchain-dir DIR     包含 bin/<架构>-linux-gnu-gcc 的目录
  --linux-ver VER         固定 Linux 版本（默认 $LINUX_VER）
  --busybox-ver VER       BusyBox 版本（默认 $BUSYBOX_VER）
  --work-dir DIR          构建临时目录的父目录（默认当前目录）
  --download-dir DIR      源码下载目录（默认工作目录下的 downloads）
  --output-dir DIR        四个 tar.gz 包的输出目录（默认当前目录）
  -j, --jobs N            并行编译线程数（默认 $JOBS）
  -h, --help              显示帮助
EOF
}
while (( $# )); do
    case $1 in
        --arch) require_option_value "$@"; ARCH=$2; shift 2 ;;
        --cross-compile) require_option_value "$@"; CROSS_PREFIX=$2; shift 2 ;;
        --toolchain-dir) require_option_value "$@"; toolchain=$2; shift 2 ;;
        --linux-ver) require_option_value "$@"; LINUX_VER=$2; shift 2 ;;
        --busybox-ver) require_option_value "$@"; BUSYBOX_VER=$2; shift 2 ;;
        --work-dir) require_option_value "$@"; work=$2; shift 2 ;;
        --download-dir) require_option_value "$@"; downloads=$2; shift 2 ;;
        --output-dir) require_option_value "$@"; out=$2; shift 2 ;;
        -j|--jobs) require_option_value "$@"; JOBS=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) error "未知选项: $1" ;;
    esac
done
require_positive_integer JOBS "$JOBS"
case $ARCH in riscv64|aarch64|i686|x86_64|loongarch64) ;; *) error "不支持的 --arch: $ARCH" ;; esac
[[ $LINUX_VER =~ ^[0-9]+(\.[0-9]+)+$ ]] || error "两种内核共用源码，请指定固定的 Linux 发布版本"
if [[ -n $toolchain ]]; then
    [[ -z $CROSS_PREFIX ]] || error "--cross-compile 和 --toolchain-dir 互斥"
    CROSS_PREFIX="$toolchain/bin/$ARCH-linux-gnu-"
fi
CROSS_PREFIX=${CROSS_PREFIX:-$ARCH-linux-gnu-}
if [[ $CROSS_PREFIX == */* ]]; then CROSS_PREFIX=$(realpath "$CROSS_PREFIX"); fi
target=$("${CROSS_PREFIX}gcc" -dumpmachine)
[[ $target == "$ARCH-linux-gnu" ]] || error "编译器目标 $target 与 $ARCH-linux-gnu 不符"
downloads=${downloads:-$work/downloads}
canonicalize_dirs work downloads out
build=$(mktemp -d "$work/build-kernels-$ARCH.XXXXXXXX")
stage=$(mktemp -d "$out/.kernels-$ARCH.XXXXXXXX")
cleanup() {
    assert_safe_to_delete "$stage"
    rm -rf -- "$stage"
    if [[ $finished == true ]]; then
        assert_safe_to_delete "$build"
        rm -rf -- "$build"
    else
        warn "失败现场保留在 $build"
    fi
}
finished=false
trap cleanup EXIT
cd "$build"
common=(--arch "$ARCH" --cross-compile "$CROSS_PREFIX" --download-dir "$downloads" -j "$JOBS")
"$repo/build-busybox.sh" "${common[@]}" --busybox-ver "$BUSYBOX_VER" --coremark
cp -p "build-busybox-$ARCH/busybox" "busybox-$ARCH"
clean_build_dir "build-busybox-$ARCH" "logs-busybox-$ARCH" true

coremark_commit=$(git -C "src-busybox-$ARCH/coremark" rev-parse HEAD)
{
    echo "Repository     : ${GITHUB_SHA:-$(git -C "$repo" rev-parse HEAD 2>/dev/null || echo unknown)}"
    echo "Build ID       : ${GITHUB_RUN_ID:-local}.${GITHUB_RUN_ATTEMPT:-${build##*.}}"
    echo "Target         : $target"
    echo "Kernel arch    : $(kernel_arch_name "$ARCH")"
    echo "Linux kernel   : $LINUX_VER"
    echo "BusyBox        : $BUSYBOX_VER"
    echo "CoreMark       : $coremark_commit"
    toolchain_versions "$CROSS_PREFIX" "${TOOLCHAIN_SOURCE:-$CROSS_PREFIX}"
    echo "Built (UTC)    : $(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > VERSIONS.txt

export INSTALL_MOD_STRIP=1
for variant in standard minimal; do
    suffix=""
    options=(--with-headers)
    if [[ "$variant" == minimal ]]; then
        suffix=-min
        options=(--image-only --defconfig "$repo/configs/kernel/${ARCH}_qemu_virt_min_defconfig")
    fi
    bundle="linux$suffix-$ARCH"
    image="linux-$ARCH-image$suffix.tar.gz"

    # 两次构建共享同一版本的干净源码，各自使用独立的 O= 和输出目录。
    step "构建 $bundle"
    "$repo/build-kernel.sh" "${common[@]}" \
        --linux-ver "$LINUX_VER" "${options[@]}" \
        --build-dir "build-$bundle" --log-dir "logs-$bundle" --output "$bundle/boot"

    release=$(<"build-$bundle/include/config/kernel.release")
    [[ -n "$release" ]] || error "$bundle 缺少内核发行版本"
    clean_build_dir "build-$bundle" "logs-$bundle" true
    mkdir -p "$bundle/bin" "$bundle/manifests"
    config_sha=$(sha256sum "$bundle/boot/config" | cut -d' ' -f1)
    {
        cat VERSIONS.txt
        echo "Kernel release : $release"
        echo "Config SHA256  : $config_sha"
    } > "$bundle/manifests/image.txt"
    cp "initrd-$ARCH.cpio" "$bundle/boot/initrd.cpio"
    cp -p "busybox-$ARCH" "$bundle/bin/busybox"
    cp -p "coremark-$ARCH" "$bundle/bin/coremark"
    write_qemu_boot_script "$ARCH" "$bundle"

    # 每个包只携带自己的文件和清单，解压顺序不限。
    if [[ "$variant" == standard ]]; then
        mv "$bundle/boot/"{build,lib} "$bundle/"
        cp "$bundle/manifests/"{image,headers}.txt
        cp "$bundle/manifests/"{image,modules}.txt
        tar -czf "$stage/linux-$ARCH-headers.tar.gz" "$bundle/build" "$bundle/manifests/headers.txt"
        tar -czf "$stage/linux-$ARCH-modules.tar.gz" "$bundle/lib/modules/$release" "$bundle/manifests/modules.txt"
    fi
    tar -czf "$stage/$image" "$bundle/boot.sh" "$bundle/boot" "$bundle/bin" "$bundle/manifests/image.txt"
done
mv -f -- "$stage/"*.tar.gz "$out/"
finished=true
ok "$ARCH 的四个内核包已生成到 $out"
