#!/usr/bin/env bash
# 从当前目录验证同一架构的标准内核三个包和最小内核启动包。
set -euo pipefail

SCRIPT_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
source "$SCRIPT_DIR/../lib.sh"

ARCH=""
CROSS_COMPILE=""
QEMU_DIR="${QEMU_DIR:-/usr/bin}"

usage() {
    cat <<EOF
用法: $(basename "$0") --arch ARCH --cross-compile PREFIX [选项]

在发布包所在目录运行，测试两种镜像、内核模块和外部模块开发环境。

  --arch ARCH            目标架构 (riscv64|aarch64|x86_64|loongarch64)
  --cross-compile PREFIX 交叉编译前缀，例如 riscv64-linux-gnu-
  --qemu-dir DIR         QEMU 系统模拟器目录 (默认: $QEMU_DIR)
  -j, --jobs N           编译线程数 (默认: $JOBS)
  -h, --help             显示帮助
EOF
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch)          require_option_value "$@"; ARCH="$2"; shift 2;;
        --cross-compile) require_option_value "$@"; CROSS_COMPILE="$2"; shift 2;;
        --qemu-dir)      require_option_value "$@"; QEMU_DIR="$2"; shift 2;;
        -j|--jobs)       require_option_value "$@"; JOBS="$2"; shift 2;;
        -h|--help)       usage;;
        *)               error "未知选项: $1";;
    esac
done

case "$ARCH" in
    riscv64|aarch64|x86_64|loongarch64) ;;
    *) error "请用 --arch 指定支持的架构: $ARCH" ;;
esac
require_positive_integer "编译线程数" "$JOBS"
[[ -n "$CROSS_COMPILE" ]] || error "必须指定 --cross-compile"
# make -C 和 boot.sh 都会切换目录，先解析相对路径。
if [[ "$CROSS_COMPILE" == */* ]]; then
    CROSS_COMPILE=$(realpath "$CROSS_COMPILE")
fi
command -v "${CROSS_COMPILE}gcc" >/dev/null || error "找不到交叉编译器: ${CROSS_COMPILE}gcc"
QEMU_DIR=$(realpath "$QEMU_DIR")

tmp_root=$(realpath "${RUNNER_TEMP:-${TMPDIR:-/tmp}}")
check=$(mktemp -d "$tmp_root/linux-packages.XXXXXX")
trap 'assert_safe_to_delete "$check" && rm -rf -- "$check"' EXIT
export TMPDIR="$check"

for suffix in "" -min; do
    bundle="$check/linux$suffix-$ARCH"
    tar -xzf "linux-$ARCH-image$suffix.tar.gz" -C "$check"
    for file in boot/config boot/vmlinux boot/System.map manifests/image.txt; do
        [[ -s "$bundle/$file" ]] || error "$bundle 缺少 $file"
    done
    for dir in build lib boot/build boot/lib; do
        [[ ! -e "$bundle/$dir" ]] || error "启动包混入了 $dir"
    done
    if [[ "$suffix" == -min ]] && grep -qx 'CONFIG_MODULES=y' "$bundle/boot/config"; then
        error "最小内核不应启用模块"
    fi
    for program in boot.sh bin/busybox bin/coremark; do
        [[ -x "$bundle/$program" ]] || error "$bundle/$program 缺少可执行权限"
    done
    "$SCRIPT_DIR/test-qemu-run.sh" --arch "$ARCH" --qemu-dir "$QEMU_DIR" \
        --bundle-dir "$bundle" --timeout 120 --verbose --strict
done

# 用解压出的开发包交叉编译，检查宿主机工具和符号表。
tar -xzf "linux-$ARCH-headers.tar.gz" -C "$check"
bundle="$check/linux-$ARCH"
headers="$bundle/build"
release=$(<"$headers/include/config/kernel.release")
cmp "$bundle/boot/config" "$headers/.config"
cmp "$bundle/manifests/"{image,headers}.txt
[[ -s "$headers/Module.symvers" ]] || error "缺少 Module.symvers"
mkdir "$check/example"
echo 'obj-m := example.o' > "$check/example/Kbuild"
cat > "$check/example/example.c" <<'EOF'
#include <linux/module.h>
static int __init example_init(void) { pr_info("测试模块已加载\n"); return 0; }
static void __exit example_exit(void) {}
module_init(example_init);
module_exit(example_exit);
MODULE_DESCRIPTION("External module build test");
MODULE_LICENSE("GPL");
EOF
make -C "$headers" ARCH="$(kernel_arch_name "$ARCH")" CROSS_COMPILE="$CROSS_COMPILE" \
    M="$check/example" -j"$JOBS" modules
vermagic=$(modinfo -F vermagic "$check/example/example.ko")
[[ "${vermagic%% *}" == "$release" ]] || error "外部模块的内核版本不匹配"

tar -xzf "linux-$ARCH-modules.tar.gz" -C "$check"
modules="$bundle/lib/modules/$release"
[[ -s "$modules/modules.dep" && -s "$modules/modules.order" ]] || error "缺少模块依赖或列表"
[[ ! -L "$modules/build" ]] || error "模块包残留构建目录链接"
while IFS=: read -r module _; do
    [[ "$module" == *.ko && -s "$modules/$module" ]] || error "模块缺失或仍被压缩: $module"
done < "$modules/modules.dep"
cmp "$bundle/manifests/"{image,modules}.txt

# 仅向测试副本追加模块。/init 在命令失败时也会关机，需核对客户机退出码。
(cd "$check/example" && echo example.ko | cpio -o -H newc) >> "$bundle/boot/initrd.cpio"
PATH="$QEMU_DIR:$PATH" timeout 120 "$bundle/boot.sh" \
    'insmod /example.ko && grep ^example /proc/modules && rmmod example' \
    < /dev/null 2>&1 | tee "$check/module.log"
grep -q '^init: exit code: 0[[:space:]]*$' "$check/module.log" || error "客户机加载或卸载模块失败"
grep -Fq 'Power down' "$check/module.log" || error "模块测试后客户机未正常关机"

ok "$ARCH 内核发布包验证通过"
