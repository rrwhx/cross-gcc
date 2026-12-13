#!/usr/bin/env bash
# 查询工具链、C 库及配套工具的最新稳定版本，兼容 Linux 和 macOS。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/lib.sh"

KERNEL_API="https://www.kernel.org/releases.json"
LLVM_API="https://api.github.com/repos/llvm/llvm-project/releases/latest"

COMPONENTS=(linux gcc binutils glibc musl gdb newlib llvm busybox qemu)
declare -A VERSION_VARS=(
    [linux]=LINUX_VER [gcc]=GCC_VER [binutils]=BINUTILS_VER
    [glibc]=GLIBC_VER [musl]=MUSL_VER [gdb]=GDB_VER
    [newlib]=NEWLIB_VER [llvm]=LLVM_VER [busybox]=BUSYBOX_VER [qemu]=QEMU_REF
)

usage() {
    cat <<EOF
用法: $(basename "$0") [选项]

查询最新稳定发布版，支持组件: ${COMPONENTS[*]}

  --only LIST     仅查询指定组件，支持逗号分隔和重复选项 (默认: 全部)
  --json          输出 JSON，仅包含查询成功的组件
  --shell         输出 export 赋值，仅包含查询成功的变量
  -h, --help      显示帮助

任一组件查询失败时返回非零，成功结果仍输出到 stdout，失败信息输出到 stderr。
QEMU 使用 QEMU_REF 输出带 v 前缀的 Git 标签，其余组件使用 *_VER。

示例:
  $(basename "$0")
  $(basename "$0") --json
  $(basename "$0") --only gdb,llvm --shell
EOF
    exit 0
}

OUTPUT_FORMAT="table"
selected_components=()
declare -A selected=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --only)
            require_option_value "$@"
            [[ -n "$2" && "$2" != ,* && "$2" != *, && "$2" != *,,* ]] \
                || error "--only 的组件列表不能为空或包含空项"
            IFS=',' read -ra names <<< "$2"
            for component in "${names[@]}"; do
                [[ "$component" =~ ^[a-z][a-z0-9-]*$ ]] && [[ -n "${VERSION_VARS[$component]:-}" ]] \
                    || error "未知组件: $component"
                if [[ -z "${selected[$component]:-}" ]]; then
                    selected_components+=("$component")
                    selected[$component]=true
                fi
            done
            shift 2;;
        --json) OUTPUT_FORMAT="json"; shift;;
        --shell) OUTPUT_FORMAT="shell"; shift;;
        -h|--help) usage;;
        *) error "未知选项: $1";;
    esac
done
[[ ${#selected_components[@]} -gt 0 ]] || selected_components=("${COMPONENTS[@]}")
command -v python3 >/dev/null 2>&1 || error "需要 python3，但当前环境未安装"

init_network
require_positive_integer DOWNLOAD_TIMEOUT "${DOWNLOAD_TIMEOUT:-10}"

# 获取页面内容，失败时由组件查询统一报告。
fetch_page() {
    local url="$1" timeout="${DOWNLOAD_TIMEOUT:-10}"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout "$timeout" --max-time 15 "$url" 2>/dev/null
    else
        wget -qO- --tries=1 --timeout="$timeout" "$url" 2>/dev/null
    fi
}

# 正则作为参数传给 Python，避免依赖 macOS grep 不支持的 -P。
extract_versions() {
    python3 -c '
import re, sys
for version in re.findall(sys.argv[1], sys.stdin.read()):
    print(version)
' "$1" 2>/dev/null
}

get_latest_matching() {
    local regex="$1" url page version
    shift
    for url in "$@"; do
        page=$(fetch_page "$url") || continue
        version=$(printf '%s\n' "$page" | extract_versions "$regex" | sort -V | tail -1) || continue
        [[ -n "$version" ]] || continue
        printf '%s\n' "$version"
        return 0
    done
    return 1
}

get_linux_version() {
    local page
    page=$(fetch_page "$KERNEL_API") || return 1
    printf '%s\n' "$page" | python3 -c '
import json, re, sys
for release in json.load(sys.stdin)["releases"]:
    version = release["version"]
    if release["moniker"] in ("stable", "longterm") and re.fullmatch(r"[0-9]+(?:\.[0-9]+)+", version):
        print(version)
        sys.exit(0)
sys.exit(1)
' 2>/dev/null
}

get_llvm_version() {
    local page
    page=$(fetch_page "$LLVM_API") || return 1
    printf '%s\n' "$page" | python3 -c '
import json, re, sys
release = json.load(sys.stdin)
if not release.get("draft", True) and not release.get("prerelease", True):
    match = re.fullmatch(r"llvmorg-([0-9]+\.[0-9]+\.[0-9]+)", release.get("tag_name", ""))
    if match:
        print(match.group(1))
        sys.exit(0)
sys.exit(1)
' 2>/dev/null
}

get_component_version() {
    local component="$1" regex urls=()
    case "$component" in
        linux) get_linux_version; return ;;
        llvm) get_llvm_version; return ;;
        gcc|binutils|glibc|gdb)
            get_mirrors gnu "$component/" urls
            if [[ "$component" == gcc ]]; then
                regex='gcc-([0-9]+\.[0-9]+\.[0-9]+)/'
            else
                regex="$component-"'([0-9]+(?:\.[0-9]+)+)\.tar\.(?:gz|bz2|xz)'
            fi ;;
        musl)
            get_mirrors musl-index "" urls
            # 上游使用 v 标签，MacPorts 列出 musl-版本.tar.gz。
            regex='(?:v|musl-)([0-9]+\.[0-9]+\.[0-9]+)(?=\.tar\.gz|[^0-9A-Za-z.+_-]|$)' ;;
        newlib)
            get_mirrors newlib-index "" urls
            regex='newlib-([0-9]+(?:\.[0-9]+)+)\.tar\.gz' ;;
        busybox)
            urls=('https://busybox.net/downloads/')
            regex='busybox-([0-9]+\.[0-9]+\.[0-9]+)\.tar\.bz2' ;;
        qemu)
            get_mirrors qemu-index "" urls
            regex='qemu-([0-9]+\.[0-9]+\.[0-9]+)\.tar\.(?:xz|bz2|gz)' ;;
    esac
    get_latest_matching "$regex" "${urls[@]}"
}

# 结果独立于 lib.sh 加载的默认值，查询失败时不冒充固定版本或旧环境变量。
fetch_failed=false
successful_components=()
declare -A versions=()
for component in "${selected_components[@]}"; do
    if version=$(retry_network get_component_version "$component") && [[ "$version" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
        [[ "$component" != qemu ]] || version="v$version"
        versions[$component]="$version"
        successful_components+=("$component")
    else
        warn "获取 $component 最新稳定版本失败"
        fetch_failed=true
    fi
done

case "$OUTPUT_FORMAT" in
    table)
        echo "┌────────────────┬────────────────┐"
        echo "│ Component      │ Latest Version │"
        echo "├────────────────┼────────────────┤"
        for component in "${successful_components[@]}"; do
            case "$component" in
                linux) label="Linux kernel";;
                gcc|gdb|llvm|qemu) label="${component^^}";;
                busybox) label="BusyBox";;
                *) label="$component";;
            esac
            printf "│ %-14s │ %-14s │\n" "$label" "${versions[$component]}"
        done
        echo "└────────────────┴────────────────┘"
        ;;
    json)
        json_args=()
        for component in "${successful_components[@]}"; do
            json_args+=("$component" "${versions[$component]}")
        done
        python3 -c 'import json, sys; print(json.dumps(dict(zip(sys.argv[1::2], sys.argv[2::2])), indent=2))' "${json_args[@]}"
        ;;
    shell)
        for component in "${successful_components[@]}"; do
            printf 'export %s="%s"\n' "${VERSION_VARS[$component]}" "${versions[$component]}"
        done
        ;;
esac

if [[ "$fetch_failed" == true ]]; then
    exit 1
fi
