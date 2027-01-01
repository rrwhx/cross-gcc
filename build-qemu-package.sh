#!/usr/bin/env bash
# 构建、验证并打包静态 QEMU，不修改宿主机的系统依赖。
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$repo/lib.sh"
build_arch=$(uname -m)
host=${QEMU_HOST:-$build_arch}
work=
out=release
usage() {
    cat <<EOF
用法: build-qemu-package.sh [选项]
  --host ARCH        QEMU 运行架构（默认本机，支持从 x86_64 交叉构建 riscv64）
  --work-dir DIR     工作目录（默认 ./work-qemu-<宿主架构>）
  --output-dir DIR   压缩包输出目录（默认 ./release）
  -j, --jobs N       并行编译线程数（默认 $JOBS）
  -h, --help         显示帮助
EOF
}
while (( $# )); do
    case $1 in
        --host) require_option_value "$@"; host=$2; shift 2 ;;
        --work-dir) require_option_value "$@"; work=$2; shift 2 ;;
        --output-dir) require_option_value "$@"; out=$2; shift 2 ;;
        -j|--jobs) require_option_value "$@"; JOBS=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) error "未知选项: $1" ;;
    esac
done
require_positive_integer JOBS "$JOBS"
case $host in x86_64|aarch64|riscv64) ;; *) error "不支持的宿主架构: $host" ;; esac
cross_args=()
strip_program="strip"
if [[ "$host" != "$build_arch" ]]; then
    [[ "$build_arch" == x86_64 && "$host" == riscv64 ]] \
        || error "不支持从 $build_arch 交叉构建 $host 宿主的 QEMU"
    cross_args=(--cross-prefix=riscv64-linux-gnu- --cpu=riscv64 --host-cc=gcc)
    strip_program=riscv64-linux-gnu-strip
fi

work=${work:-work-qemu-$host}
canonicalize_dirs work out
cd "$work"
qemu_package_targets user_cpus system_cpus utils
targets=("${user_cpus[@]/%/-linux-user}" "${system_cpus[@]/%/-softmmu}")
src="qemu-${QEMU_REF#v}"
download_mirrored qemu "$src.tar.xz" "$src.tar.xz"
extract_source_archive "$src.tar.xz" "$src"

# 保留上游的功能探测。以下后端依赖的静态库在构建容器中不齐全。
"$repo/build-qemu.sh" -j "$JOBS" --src-dir "$src" --build-dir build-qemu --install-dir install-qemu \
    --static --targets "$(IFS=,; echo "${targets[*]}")" -- \
    "${cross_args[@]}" --disable-download --enable-tools --enable-tcg --enable-kvm \
    --enable-slirp --enable-virtfs --enable-vnc \
    --disable-gio --disable-curl --disable-libiscsi --disable-libusb --disable-usb-redir

stage=$(mktemp -d "$out/.qemu.XXXXXXXX")
trap 'assert_safe_to_delete "$stage" && rm -rf -- "$stage"' EXIT
package="qemu-linux-$host"
root="$stage/$package"
bin="$root/bin"
data="$root/share/qemu"
mkdir -p "$bin" "$data"
cp "$src"/{COPYING,COPYING.LIB,LICENSE} "$root/"
{
    echo "Repository : ${GITHUB_SHA:-$(git -C "$repo" rev-parse HEAD 2>/dev/null || echo unknown)}"
    echo "QEMU       : $QEMU_REF"
    echo "Host       : Linux $host"
    echo "User       : ${user_cpus[*]}"
    echo "System     : ${system_cpus[*]}"
    echo "Utils      : ${utils[*]}"
    echo "Source     : ${DOWNLOAD_URL:-$src.tar.xz}"
} > "$root/VERSIONS.txt"

programs=("${user_cpus[@]/#/qemu-}" "${system_cpus[@]/#/qemu-system-}" "${utils[@]}")
for program in "${programs[@]}"; do
    install -s --strip-program="$strip_program" -m 755 "install-qemu/bin/$program" "$bin/"
done

# QEMU 按 bin/ 的相对位置查找固件、网卡 ROM 和 VNC 键盘映射。
firmware=install-qemu/share/qemu
cp -a "$firmware"/{keymaps,bios*.bin,vgabios*.bin,kvmvapic.bin,linuxboot_dma.bin} \
    "$firmware"/{multiboot_dma.bin,pvh.bin,qboot.rom,efi-*.rom,pxe-*.rom,opensbi-*.bin} "$data/"
cp "$src/pc-bios/README" "$data/"
mkdir -p "$root/licenses"/{ipxe,opensbi,qboot,seabios}
cp "$src"/roms/ipxe/COPYING* "$root/licenses/ipxe/"
cp "$src"/roms/opensbi/{COPYING.BSD,ThirdPartyNotices.md} "$root/licenses/opensbi/"
cp "$src"/roms/qboot/LICENSE "$root/licenses/qboot/"
cp "$src"/roms/seabios/COPYING* "$root/licenses/seabios/"

"$repo/test/test-qemu-package.sh" --install-dir "$root"
tar -cJf "$stage/$package.tar.xz" -C "$stage" "$package"
mv -f "$stage/$package.tar.xz" "$out/"
ok "已生成 $out/$package.tar.xz"
