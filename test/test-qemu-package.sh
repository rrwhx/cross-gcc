#!/usr/bin/env bash
# 直接测试解压后的 QEMU 包，临时磁盘和监控日志均写入独立目录。
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/lib.sh"
root=
usage() {
    cat <<'EOF'
用法: test-qemu-package.sh --install-dir DIR
  --install-dir DIR  已解压的 qemu-linux-<架构> 目录，含 bin 和 share/qemu
  -h, --help         显示帮助
跨架构测试时需要在 PATH 中提供宿主架构对应的 QEMU User。
EOF
}
while (( $# )); do
    case $1 in
        --install-dir) require_option_value "$@"; root=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) error "未知选项: $1" ;;
    esac
done
[[ -n $root && -f $root/VERSIONS.txt ]] || error "请指定包含 VERSIONS.txt 的 --install-dir"
host=$(awk '$1=="Host" && $3=="Linux" {print $4}' "$root/VERSIONS.txt")
case "$host" in
    x86_64|aarch64|riscv64) ;;
    *) error "不支持的 QEMU 宿主架构: $host" ;;
esac
runner=()
if [[ $host != "$(uname -m)" ]]; then
    qemu=$(find_qemu_user "$host" "${QEMU_DIR:-}") || error "未找到 qemu-$host"
    runner=("$qemu")
fi
bin="$root/bin"
data="$root/share/qemu"
qemu_package_targets user_cpus system_cpus utils
programs=("${user_cpus[@]/#/qemu-}" "${system_cpus[@]/#/qemu-system-}" "${utils[@]}")
for program in "${programs[@]}"; do
    [[ -x $bin/$program ]] || error "缺少可执行文件 $program"
    "${runner[@]}" "$bin/$program" --version
done
verify_static_binaries --require "$bin"/*
for file in bios-256k.bin vgabios-stdvga.bin opensbi-riscv64-generic-fw_dynamic.bin keymaps/en-us; do
    [[ -s "$data/$file" ]] || error "系统模拟器缺少运行文件: $file"
done

stage=$(mktemp -d)
trap 'assert_safe_to_delete "$stage" && rm -rf -- "$stage"' EXIT
# 通过监控器检查 SLIRP，再写入和读回磁盘数据。
step "验证系统模拟器与磁盘工具"
printf 'info usernet\nquit\n' | timeout 30 "${runner[@]}" "$bin/qemu-system-x86_64" \
    -M q35 -S -display none -monitor stdio \
    -netdev user,id=net0,restrict=on -device virtio-net-pci,netdev=net0 > "$stage/usernet.log"
grep -Fq net0 "$stage/usernet.log" || error "SLIRP 网络初始化失败"
"${runner[@]}" "$bin/qemu-img" create -f qcow2 "$stage/test.qcow2" 16M
"${runner[@]}" "$bin/qemu-io" -f qcow2 -c 'write -P 0x5a 0 64k' -c 'read -P 0x5a 0 64k' "$stage/test.qcow2"
"${runner[@]}" "$bin/qemu-img" check "$stage/test.qcow2"
ok "$host QEMU 包验证通过"
