#!/usr/bin/env bash
# 构建可分发包的公共参数。编译选项与并发检测仍交给 build.py。
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/lib.sh"

package_usage() {
    echo "用法: $(basename "$0") ${selection:+$selection }--target TRIPLE [选项]"
    cat <<'EOF'
  --target TRIPLE    目标三元组，例如 riscv64-linux-gnu
  --toolchain DIR    工具链目录，省略时使用系统原生或交叉编译器
  --work-dir DIR     工作目录（默认 crossbuild/out/<包名>-<目标>）
  --output-dir DIR   压缩包输出目录（默认当前目录）
  -j, --jobs N       编译线程数，默认由 build.py 探测
  -h, --help         显示帮助
EOF
    if [[ $kind == js || $kind == python ]]; then
        echo "  --qemu-dir DIR     跨架构运行测试用的 QEMU User 目录"
    fi
    if [[ $kind == js ]]; then
        echo "  --reuse            复核并复用工作目录下的 stage，跳过编译"
        echo "  bundle             合并工作目录中同一目标的 part-*.tar.gz（默认当前目录）"
    fi
}

package_init() {
    local kind=$1 selection selected=false
    shift
    target=
    toolchain=
    work=
    out=$PWD
    qemu_dir=${QEMU_DIR:-}
    reuse=false
    args=()
    case $kind in
        python) selection='[python|python-dynamic]'; package=python ;;
        js) selection='node|jsc|v8|bundle'; package= ;;
        programs|benchmarks) selection=; package=$kind ;;
    esac
    while (( $# )); do
        case "$1" in
            -h|--help) package_usage; exit 0 ;;
            --target) require_option_value "$@"; target=$2; shift 2 ;;
            --toolchain) require_option_value "$@"; toolchain=$2; shift 2 ;;
            --work-dir) require_option_value "$@"; work=$2; shift 2 ;;
            --output-dir) require_option_value "$@"; out=$2; shift 2 ;;
            --qemu-dir)
                [[ $kind == js || $kind == python ]] || error "该构建入口不接受 --qemu-dir"
                require_option_value "$@"; qemu_dir=$2; shift 2 ;;
            -j|--jobs) require_positive_integer "$1" "${2:-}"; args+=(-j "$2"); shift 2 ;;
            --reuse) [[ $kind == js ]] || error "--reuse 仅用于 JS"; reuse=true; shift ;;
            *)
                [[ $selected == false ]] || error "每次只能指定一个运行时"
                selected=true
                case "$kind:$1" in
                    python:python|python:python-dynamic|js:node|js:jsc|js:v8|js:bundle) package=$1 ;;
                    *) error "未知参数: $1" ;;
                esac
                shift ;;
        esac
    done
    [[ -n $package ]] || error "请选择 $selection"
    [[ $target =~ ^[a-zA-Z0-9_]+-linux-gnu$ ]] || error "请指定 --target <架构>-linux-gnu"
    args+=(--target "$target" --strip)
    if [[ -n $toolchain ]]; then
        toolchain=$(realpath "$toolchain")
        args+=(--toolchain "$toolchain")
    fi
    prefix="${toolchain:+$toolchain/bin/}$target-"
    origin=${TOOLCHAIN_SOURCE:-${toolchain:-system}}
    if [[ $package == bundle ]]; then
        [[ $reuse == false ]] || error "bundle 不接受 --reuse"
        work=${work:-$PWD}
    fi
    work=${work:-$repo/crossbuild/out/$package-$target}
    canonicalize_dirs work out
    stage=$(mktemp -d "$out/.$package-$target.XXXXXXXX")
    trap 'assert_safe_to_delete "$stage" && rm -rf -- "$stage"' EXIT
}

# 外部文件名保留包名，内部按目标合并。清单和许可证按包隔离，避免解压顺序影响结果。
publish_package() {
    local name=$1 kind=${1%-$target} top="programs-$target" section
    local src="$stage/$name" dest="$stage/$kind/$top"
    mkdir -p "$dest"
    for section in manifests licenses; do
        if [[ -d $src/$section ]]; then
            mkdir -p "$dest/$section"
            mv "$src/$section" "$dest/$section/$kind"
        fi
    done
    if [[ -f $src/VERSIONS.txt ]]; then
        mkdir -p "$dest/manifests/$kind"
        mv "$src/VERSIONS.txt" "$dest/manifests/$kind/"
    fi
    mv "$src/"* "$dest/"
    tar -czf "$stage/$name.tar.gz" -C "$stage/$kind" "$top"
    mv -f "$stage/$name.tar.gz" "$out/"
    ok "已生成 $out/$name.tar.gz"
}
