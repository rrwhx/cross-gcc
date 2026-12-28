#!/usr/bin/env bash
# 从仓库根目录运行。将静态模拟器、磁盘工具及运行文件打入同一个包。
set -euo pipefail
source ./lib.sh

build_arch=$(uname -m)
host=${QEMU_HOST:-$build_arch}
cross_args=()
runner=()
strip_program=strip
if [[ "$host" != "$build_arch" ]]; then
    [[ "$build_arch" == x86_64 && "$host" == riscv64 ]] \
        || error "不支持从 $build_arch 交叉构建 $host 宿主的 QEMU"
    cross_args=(--cross-prefix=riscv64-linux-gnu- --cpu=riscv64 --host-cc=gcc)
    strip_program=riscv64-linux-gnu-strip
    runner=(qemu-riscv64)
fi

user_cpus=(aarch64 i386 loongarch64 riscv32 riscv64 x86_64)
system_cpus=(aarch64 i386 loongarch64 riscv64 x86_64)
utils=(qemu-img qemu-io qemu-nbd qemu-storage-daemon)
targets=("${user_cpus[@]/%/-linux-user}" "${system_cpus[@]/%/-softmmu}")
src="qemu-${QEMU_REF#v}"
download_mirrored qemu "$src.tar.xz" "$src.tar.xz"
extract_source_archive "$src.tar.xz" "$src"

# 保留上游的功能探测。Ubuntu 24.04 缺少以下后端的部分静态依赖。
./build-qemu.sh --src-dir "$src" --build-dir build-qemu --install-dir install-qemu \
    --static --targets "$(IFS=,; echo "${targets[*]}")" -- \
    "${cross_args[@]}" --disable-download --enable-tools --enable-tcg --enable-kvm \
    --enable-slirp --enable-virtfs --enable-vnc \
    --disable-gio --disable-curl --disable-libiscsi --disable-libusb --disable-usb-redir

mkdir -p release
stage=$(mktemp -d release/.qemu.XXXXXXXX)
trap 'assert_safe_to_delete "$stage" && rm -rf -- "$stage"' EXIT
package="qemu-linux-$host"
root="$stage/$package"
bin="$root/bin"
data="$root/share/qemu"
mkdir -p "$bin" "$data"
cp "$src"/{COPYING,COPYING.LIB,LICENSE} "$root/"
{
    echo "Repository : $GITHUB_SHA"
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
    "${runner[@]}" "$bin/$program" --version
done
verify_static_binaries --require "$bin"/*

# QEMU 按 bin/ 的相对位置查找固件、网卡 ROM 和 VNC 键盘映射。
firmware=install-qemu/share/qemu
cp -a "$firmware"/{keymaps,bios*.bin,vgabios*.bin,kvmvapic.bin,linuxboot_dma.bin} \
    "$firmware"/{multiboot_dma.bin,pvh.bin,qboot.rom,efi-*.rom,pxe-*.rom,opensbi-*.bin} "$data/"
cp "$src/pc-bios/README" "$data/"
for file in bios-256k.bin vgabios-stdvga.bin opensbi-riscv64-generic-fw_dynamic.bin keymaps/en-us; do
    [[ -s "$data/$file" ]] || error "系统模拟器缺少运行文件: $file"
done
mkdir -p "$root/licenses"/{ipxe,opensbi,qboot,seabios}
cp "$src"/roms/ipxe/COPYING* "$root/licenses/ipxe/"
cp "$src"/roms/opensbi/{COPYING.BSD,ThirdPartyNotices.md} "$root/licenses/opensbi/"
cp "$src"/roms/qboot/LICENSE "$root/licenses/qboot/"
cp "$src"/roms/seabios/COPYING* "$root/licenses/seabios/"

# 使用待发布的程序验证 SLIRP 和磁盘读写。
step "验证系统模拟器与磁盘工具"
printf 'info usernet\nquit\n' | timeout 30 "${runner[@]}" "$bin/qemu-system-x86_64" \
    -M q35 -S -display none -monitor stdio \
    -netdev user,id=net0,restrict=on -device virtio-net-pci,netdev=net0 > "$stage/usernet.log"
grep -Fq net0 "$stage/usernet.log" || error "SLIRP 网络初始化失败"
"${runner[@]}" "$bin/qemu-img" create -f qcow2 "$stage/test.qcow2" 16M
"${runner[@]}" "$bin/qemu-io" -f qcow2 -c 'write -P 0x5a 0 64k' -c 'read -P 0x5a 0 64k' "$stage/test.qcow2"
"${runner[@]}" "$bin/qemu-img" check "$stage/test.qcow2"

tar -cJf "$stage/$package.tar.xz" -C "$stage" "$package"
mv -f "$stage/$package.tar.xz" release/
