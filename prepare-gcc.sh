#!/usr/bin/env bash
set -euo pipefail

if [[ $# -gt 0 ]]; then
    case "$1" in
        -h|--help) echo "用法: $(basename "$0")（在 GCC 源码根目录获取构建依赖）"; exit 0;;
        *) echo "错误: 未知参数: $1" >&2; exit 1;;
    esac
fi

# 检查 download_prerequisites 文件是否存在
if [ ! -f "./contrib/download_prerequisites" ]; then
    echo "错误: ./contrib/download_prerequisites 文件不存在！"
    exit 1
fi

# 检查压缩包完整性
check_archive_integrity() {
    local filename="$1"
    local archive_name="${2:-$filename}"

    # 根据文件扩展名使用不同的验证方法
    case "$archive_name" in
        *.tar.gz|*.tgz)
            if ! gzip -t "$filename" 2>/dev/null; then
                echo "错误: gzip 完整性检查失败: $filename"
                return 1
            fi
            ;;
        *.tar.bz2|*.tbz2)
            if ! bzip2 -t "$filename" 2>/dev/null; then
                echo "错误: bzip2 完整性检查失败: $filename"
                return 1
            fi
            ;;
        *.tar.xz|*.txz)
            if ! xz -t "$filename" 2>/dev/null; then
                echo "错误: xz 完整性检查失败: $filename"
                return 1
            fi
            ;;
        *)
            # 对于未知格式，尝试列出内容
            if ! tar -tf "$filename" >/dev/null 2>&1; then
                echo "错误: 无法验证压缩包完整性: $filename"
                return 1
            fi
            ;;
    esac

    return 0
}

# 检查文件完整性
check_file_integrity() {
    local filename="$1"
    # 检查文件是否存在
    if [ ! -f "$filename" ]; then
        return 1
    fi

    # 检查压缩包完整性
    if ! check_archive_integrity "$filename"; then
        return 1
    fi

    return 0
}

# 下载文件函数
download_file() {
    local url="$1"
    local filename="$2"
    local max_retries=2

    # 检查文件是否存在且有效
    if check_file_integrity "$filename"; then
        echo "文件已验证: $filename (跳过下载)"
        return 0
    fi
    if [[ -d "$filename" ]]; then
        echo "错误: 下载目标是目录: $filename"
        return 1
    fi

    for ((attempt=1; attempt<=max_retries; attempt++)); do
        echo "正在下载 [$attempt/$max_retries]: $url"

        local dl_success=false
        local temp_file
        temp_file="$(mktemp "${filename}.part.XXXXXX")" || return 1

        if command -v curl > /dev/null; then
             if curl -fSL --insecure --progress-bar -o "$temp_file" "$url"; then
                 dl_success=true
             fi
        elif command -v wget > /dev/null; then
             if wget --no-check-certificate --quiet --show-progress -O "$temp_file" "$url"; then
                 dl_success=true
             fi
        else
             rm -f -- "$temp_file"
             echo "错误: 未找到 curl 或 wget，无法下载文件"
             exit 1
        fi

        if $dl_success; then
            # 按原始扩展名验证临时文件，完整后再原子替换最终文件。
            if check_archive_integrity "$temp_file" "$filename"; then
                if ! mv -f -- "$temp_file" "$filename"; then
                    rm -f -- "$temp_file"
                    echo "错误: 无法保存下载文件: $filename"
                    return 1
                fi
                echo "下载成功: $filename"
                return 0
            else
                echo "下载文件不完整: $filename"
            fi
        else
            echo "下载失败: $filename"
        fi

        # 失败只清理临时文件，保留原有文件直到新下载完成。
        rm -f -- "$temp_file"

        # 尝试备用源（仅对isl）
        if [[ "$filename" == *"isl"* && $attempt -eq 1 ]]; then
            echo "尝试备用源: https://libisl.sourceforge.io/$filename"
            url="https://libisl.sourceforge.io/$filename"
            continue
        fi

        sleep 1  # 重试前等待
    done

    echo "错误: 无法下载有效文件: $filename"
    return 1
}

extract_pkg() {
    local key="$1"
    local prefix="$2"
    grep "^${key}=" ./contrib/download_prerequisites 2>/dev/null \
        | grep -oE "${prefix}-[0-9][0-9.a-z]*\.tar\.(gz|bz2|xz)" \
        | head -1 || true
}

    gmp_file=$(extract_pkg "gmp"     "gmp")
   mpfr_file=$(extract_pkg "mpfr"    "mpfr")
    mpc_file=$(extract_pkg "mpc"     "mpc")
    isl_file=$(extract_pkg "isl"     "isl")
gettext_file=$(extract_pkg "gettext" "gettext")

# 下载所有文件
if [ -n "$gmp_file" ]; then
    download_file "https://mirrors.tuna.tsinghua.edu.cn/gnu/gmp/${gmp_file}" "$gmp_file" || exit 1
fi

if [ -n "$mpfr_file" ]; then
    download_file "https://mirrors.tuna.tsinghua.edu.cn/gnu/mpfr/${mpfr_file}" "$mpfr_file" || exit 1
fi

if [ -n "$mpc_file" ]; then
    download_file "https://mirrors.tuna.tsinghua.edu.cn/gnu/mpc/${mpc_file}" "$mpc_file" || exit 1
fi

if [ -n "$gettext_file" ]; then
    download_file "https://mirrors.tuna.tsinghua.edu.cn/gnu/gettext/${gettext_file}" "$gettext_file" || exit 1
fi

if [ -n "$isl_file" ]; then
    # download_file "https://gcc.gnu.org/pub/gcc/infrastructure/${isl_file}" "$isl_file" || exit 1
    download_file "https://mirrors.nju.edu.cn/sourceware/gcc/infrastructure/${isl_file}" "$isl_file" || exit 1
fi

# 运行原始脚本（跳过下载）
echo "运行 ./contrib/download_prerequisites (跳过下载)..."
./contrib/download_prerequisites

echo "所有依赖已准备就绪且通过完整性检查！"
