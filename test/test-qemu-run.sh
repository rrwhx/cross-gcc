#!/usr/bin/env bash
set -euo pipefail

if command -v readlink >/dev/null 2>&1; then
    SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
else
    SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/$(basename "${BASH_SOURCE[0]}")"
fi
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"

source "$SCRIPT_DIR/../lib.sh"

# ---------------------------------------------------------------------------
# 配置
# ---------------------------------------------------------------------------
QEMU_DIR="${QEMU_DIR:-$HOME/qemu_upstream/build}"
IMAGES_DIR_DEFAULT="${IMAGES_DIR:-$PWD}"
IMAGES_DIR=""
BUNDLE_DIR=""
TIMEOUT="${TIMEOUT:-30}"
VERBOSE=false
STRICT=false

# ---------------------------------------------------------------------------
# 按架构构造 QEMU 命令
# ---------------------------------------------------------------------------
ALL_ARCHS=(aarch64 loongarch64 riscv64 i686 x86_64)

build_qemu_cmd() {
    local arch="$1" kernel="$2" initrd="$3" machine=virt cpu console_args
    case "$arch" in
        aarch64)     cpu=neoverse-n2; console_args="console=ttyAMA0" ;;
        loongarch64) cpu=la464; console_args="console=ttyS0" ;;
        riscv64)     cpu=rva23s64; console_args="earlycon=sbi console=ttyS0" ;;
        i686)        machine=q35; cpu=qemu32; console_args="earlyprintk=ttyS0,115200 console=ttyS0" ;;
        x86_64)      machine=q35; cpu=qemu64; console_args="earlyprintk=ttyS0,115200 console=ttyS0" ;;
        *) error "不支持的架构: $arch" ;;
    esac
    cmd=("$QEMU_DIR/qemu-system-$(qemu_arch_name "$arch")"
        -nographic -m 1G -no-reboot -nic none
        -M "$machine" -cpu "$cpu"
        -kernel "$kernel" -initrd "$initrd"
        -append "$console_args rdinit=/sbin/poweroff -- -f")
}

# ---------------------------------------------------------------------------
# 参数解析
# ---------------------------------------------------------------------------
ARCHS=()

usage() {
    cat <<EOF
用法: $(basename "$0") [选项]

使用 QEMU 启动交叉编译的内核 + initramfs 进行冒烟测试

  --arch LIST     要测试的架构（逗号分隔，默认: 全部）
                  支持: ${ALL_ARCHS[*]}

  --qemu-dir      QEMU 二进制目录 (默认: \$QEMU_DIR 或 ~/qemu_upstream/build)
  --images-dir    内核/initramfs 所在目录 (默认: 当前目录)
  --bundle-dir    单个解压后的启动包目录，需指定一个 --arch，与 --images-dir 互斥
  --timeout       单次启动超时秒数 (默认: $TIMEOUT)
  --verbose       显示 QEMU 输出（用于调试）
  --strict        跳过或未看到内核关机消息也视为失败
  -h,--help       显示帮助

示例:
  $(basename "$0")                          # 测试所有架构
  $(basename "$0") --arch riscv64,aarch64          # 仅测试指定架构
  $(basename "$0") --arch x86_64 --bundle-dir ./linux-min-x86_64
  $(basename "$0") --images-dir ./release   # 指定产物目录
  $(basename "$0") --verbose --arch riscv64        # 调试模式查看输出
EOF
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch)
            require_option_value "$@"
            [[ -n "$2" && "$2" != ,* && "$2" != *, && "$2" != *,,* ]] || error "--arch 的列表不能为空或包含空项"
            IFS=',' read -ra ARCHS <<< "$2"; shift 2;;
        --qemu-dir)    require_option_value "$@"; QEMU_DIR="$2"; shift 2;;
        --images-dir)  require_option_value "$@"; IMAGES_DIR="$2"; shift 2;;
        --bundle-dir)  require_option_value "$@"; BUNDLE_DIR="$2"; shift 2;;
        --timeout)     require_option_value "$@"; require_positive_integer "$1" "$2"; TIMEOUT="$2"; shift 2;;
        --verbose)     VERBOSE=true; shift;;
        --strict)      STRICT=true; shift;;
        -h|--help)     usage;;
        *)             error "未知选项: $1";;
    esac
done

require_positive_integer "运行超时" "$TIMEOUT"

if [[ -n "$BUNDLE_DIR" ]]; then
    [[ -z "$IMAGES_DIR" ]] || error "--bundle-dir 与 --images-dir 不能同时使用"
    [[ ${#ARCHS[@]} -eq 1 ]] || error "--bundle-dir 需要通过 --arch 指定一个架构"
else
    IMAGES_DIR="${IMAGES_DIR:-$IMAGES_DIR_DEFAULT}"
    [[ ${#ARCHS[@]} -eq 0 ]] && ARCHS=("${ALL_ARCHS[@]}")
fi

# ---------------------------------------------------------------------------
# 前置检查
# ---------------------------------------------------------------------------
preflight_check() {
    local arch="$1" kernel="$2" initrd="$3" qemu_bin="${cmd[0]}"

    if [[ ! -x "$qemu_bin" ]]; then
        warn "QEMU 不存在: $qemu_bin，跳过 $arch"
        return 1
    fi
    if [[ ! -f "$kernel" ]]; then
        warn "内核不存在: $kernel，跳过 $arch"
        return 1
    fi
    if [[ ! -f "$initrd" ]]; then
        warn "initramfs 不存在: $initrd，跳过 $arch"
        return 1
    fi
    return 0
}

# ---------------------------------------------------------------------------
# 执行
# ---------------------------------------------------------------------------
PASS=0
FAIL=0
SKIP=0
qemu_log=$(mktemp)
trap 'rm -f -- "$qemu_log"' EXIT

for arch in "${ARCHS[@]}"; do
    image=$(kernel_image_name "$arch")
    if [[ -n "$BUNDLE_DIR" ]]; then
        kernel="$BUNDLE_DIR/boot/$image"
        initrd="$BUNDLE_DIR/boot/initrd.cpio"
    else
        kernel="$IMAGES_DIR/$arch-$image"
        initrd="$IMAGES_DIR/initrd-$arch.cpio"
    fi
    build_qemu_cmd "$arch" "$kernel" "$initrd"

    if ! preflight_check "$arch" "$kernel" "$initrd"; then
        ((++SKIP))
        continue
    fi

    step "=== 测试 $arch ==="
    info "${cmd[*]}"

    start_time=$(date +%s)

    ret=0
    if [[ "$VERBOSE" == true ]]; then
        timeout "$TIMEOUT" "${cmd[@]}" < /dev/null 2>&1 | tee "$qemu_log" || ret=$?
    else
        timeout "$TIMEOUT" "${cmd[@]}" < /dev/null > "$qemu_log" 2>&1 || ret=$?
    fi

    elapsed=$(( $(date +%s) - start_time ))

    # 使用 -no-reboot 时，客户机异常重启也可能让 QEMU 返回 0。
    if [[ $ret -eq 0 && "$STRICT" == true ]] && ! grep -Fq 'Power down' "$qemu_log"; then
        warn "$arch: QEMU 已退出，但未看到内核关机消息 (${elapsed}s)"
        ((++FAIL))
    elif [[ $ret -eq 0 ]]; then
        ok "$arch: 启动并正常关机 (${elapsed}s)"
        ((++PASS))
    elif [[ $ret -eq 124 ]]; then
        warn "$arch: 超时 (${TIMEOUT}s)"
        ((++FAIL))
    else
        warn "$arch: 退出码 $ret (${elapsed}s)"
        ((++FAIL))
    fi
done

# ---------------------------------------------------------------------------
# 汇总
# ---------------------------------------------------------------------------
echo ""
info "=== 测试汇总 ==="
info "通过: $PASS  失败: $FAIL  跳过: $SKIP"
if [[ "$STRICT" == true ]]; then
    [[ $FAIL -eq 0 && $SKIP -eq 0 && $PASS -gt 0 ]] && ok "全部通过" || error "存在失败或被跳过的测试 (--strict)"
else
    [[ $FAIL -eq 0 && $PASS -gt 0 ]] && ok "全部通过" || error "存在失败或没有实际通过的测试"
fi
