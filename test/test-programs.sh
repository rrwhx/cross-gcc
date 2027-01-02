#!/usr/bin/env bash
# 检查完整的 Programs 安装树，包括单个构建清单可能没有覆盖的文件。
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/lib.sh"
target=
root=
qemu_dir=${QEMU_DIR:-}
run=auto
usage() {
    cat <<EOF
用法: test-programs.sh --target TRIPLE --install-dir DIR [选项]
  --target TRIPLE    发布包目标三元组
  --install-dir DIR  包含 usr/bin 的安装目录
  --run              跨架构也运行压缩工具和 mbw，使用 QEMU User
  --qemu-dir DIR     QEMU User 所在目录（默认使用 QEMU_DIR 或 PATH）
  -h, --help         显示帮助
检查工具和合并安装树的 ELF。动态 Python 的私有运行库允许动态链接。
默认仅在本机架构上执行程序。
EOF
}
while (( $# )); do
    case $1 in
        --target) require_option_value "$@"; target=$2; shift 2 ;;
        --install-dir) require_option_value "$@"; root=$2; shift 2 ;;
        --qemu-dir) require_option_value "$@"; qemu_dir=$2; shift 2 ;;
        --run) run=yes; shift ;;
        -h|--help) usage; exit 0 ;;
        *) error "未知选项: $1" ;;
    esac
done
[[ -n $target && -n $root && -d $root/usr/bin ]] || error "请指定 --target 和有效的 --install-dir"
bin="$root/usr/bin"
for tool in coremark fio mbw strace stress-ng memtester iperf3 lz4 zstd sqlite3 nginx \
            gzip bzip2 xz libdeflate-gzip brotli pigz; do
    [[ -x $bin/$tool ]] || error "缺少 $tool"
done

python3 -B - "$repo/crossbuild" "$target" "$root" <<'PYTHON'
import os
from pathlib import Path
import shutil
import subprocess
import sys

modules, target, root = sys.argv[1:]
sys.path.insert(0, modules)
from toolchain import inspect_elf

reader = shutil.which(target + "-readelf") or "readelf"
root = Path(root)
runtime = root / "usr/lib/python-runtime"
dynamic = (root / "manifests/python-dynamic" / f"{target}.json").is_file()
if dynamic and (root / "manifests/python" / f"{target}.json").is_file():
    sys.exit("同一目录中存在两种 Python，请分别解压到不同的空目录")
count = 0
for path in root.rglob("*"):
    if not path.is_file() or path.is_symlink():
        continue
    with path.open("rb") as f:
        if f.read(4) != b"\x7fELF":
            continue
    desc = subprocess.check_output(["file", "-b", path], text=True, env=dict(os.environ, LC_ALL="C"))
    if "executable" in desc:
        # 启动器 usr/bin/python3 仍须静态链接，私有解释器也要检查架构。
        inspect_elf(path, target, not (dynamic and path.parent == runtime), reader=reader)
        count += 1
if not count:
    sys.exit("未找到 ELF 可执行文件")
print(f"已检查 {count} 个 {target} ELF 程序的架构和链接方式")
PYTHON

runner=()
arch=$(qemu_arch_name "${target%%-*}")
if [[ $arch != "$(qemu_arch_name "$(uname -m)")" ]]; then
    [[ $run == yes ]] || { info "跳过跨架构运行，可用 --run 启用"; exit 0; }
    qemu=$(find_qemu_user "$arch" "$qemu_dir") || error "未找到 qemu-$arch"
    runner=("$qemu")
fi
tmp=$(mktemp -d)
trap 'assert_safe_to_delete "$tmp" && rm -rf -- "$tmp"' EXIT
input="$tmp/compression-input"
printf 'crossbuild\0compression\377\n' > "$input"
for tool in gzip bzip2 xz libdeflate-gzip brotli pigz; do
    step "测试 $tool"
    "${runner[@]}" "$bin/$tool" -c < "$input" > "$input.$tool"
    "${runner[@]}" "$bin/$tool" -dc < "$input.$tool" | cmp - "$input"
done
"${runner[@]}" "$bin/libdeflate-gunzip" -c < "$input.gzip" | cmp - "$input"
"${runner[@]}" "$bin/unpigz" -c < "$input.libdeflate-gzip" | cmp - "$input"
"${runner[@]}" "$bin/gzip" -dc < "$input.pigz" | cmp - "$input"

"${runner[@]}" "$bin/nginx" -v
"${runner[@]}" "$bin/mbw" -n 1 1
ok "$target 程序测试通过"
