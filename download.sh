#!/usr/bin/env bash
# 由 lib.sh 加载。先解析入口参数，再在需要选择镜像时初始化一次。
init_network() {
    local trace="" loc=""
    case "${CN:-}" in
        0|1) export CN; return 0 ;;
        "") ;;
        *) error "CN 只能设为 0 或 1" ;;
    esac
    # 使用与下载相同的代理环境，只读取出口地区，不记录 IP 等响应内容。
    if command -v curl >/dev/null; then
        trace=$(curl -fsS --connect-timeout 2 --max-time 4 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null) || trace=""
    elif command -v wget >/dev/null; then
        trace=$(wget -qO- --timeout=4 --tries=1 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null) || trace=""
    fi
    loc=$(awk -F= 'NF == 2 && $1 == "loc" {sub(/\r$/, "", $2); print $2}' <<< "$trace")
    case "$loc" in
        CN) CN=1 ;;
        XX|ZZ) CN=1; loc="" ;;
        [A-Z][A-Z]) CN=0 ;;
        *) CN=1; loc="" ;;
    esac
    export CN
    info "下载源优先区域: CN=$CN (${loc:-探测失败，默认国内})" >&2
}

# 重试 Git 联网操作、版本查询。丢弃失败时的部分输出，避免污染解析结果。
retry_network() {
    local output round rounds="${DOWNLOAD_RETRIES:-2}"
    require_positive_integer DOWNLOAD_RETRIES "$rounds"
    for ((round=1; round<=10#$rounds; round++)); do
        if output=$("$@"); then
            [[ -z "$output" ]] || printf '%s\n' "$output"
            return 0
        fi
        if (( round < 10#$rounds )); then
            warn "联网操作失败，稍后重试 ($round/$rounds)"
            sleep 3
        fi
    done
    return 1
}

# 保留原归档名判断格式，避免把 HTML 错误页或传输中断的文件写入缓存。
archive_valid() {
    [[ -s "$1" && -f "$1" ]] || return 1
    case "${2:-$1}" in
        *.tar.gz|*.tgz)   tar -tzf "$1" >/dev/null 2>&1 ;;
        *.tar.bz2|*.tbz2) tar -tjf "$1" >/dev/null 2>&1 ;;
        *.tar.xz|*.txz)   tar -tJf "$1" >/dev/null 2>&1 ;;
    esac
}

# Gentoo 按文件名的 BLAKE2b 前两位分目录，只在实际使用该镜像时计算。
resolve_download_url() {
    local url="$1" filename="${1##*/}" key
    if [[ "$url" == *'{gentoo_dir}'* ]]; then
        if command -v b2sum >/dev/null; then
            key=$(printf '%s' "$filename" | b2sum) || return 1
        else
            key=$(python3 -c 'import hashlib, sys; print(hashlib.blake2b(sys.argv[1].encode()).hexdigest())' "$filename") || return 1
        fi
        url="${url//\{gentoo_dir\}/${key:0:2}}"
    fi
    printf '%s\n' "$url"
}

# 同目录临时文件，所有来源失败时也不破坏原有缓存。
download_from_urls() (
    local dest="$1" tmp url candidate round
    shift
    local timeout="${DOWNLOAD_TIMEOUT:-10}" rounds="${DOWNLOAD_RETRIES:-2}"
    require_positive_integer DOWNLOAD_TIMEOUT "$timeout"
    require_positive_integer DOWNLOAD_RETRIES "$rounds"
    local cmd=()
    if command -v curl >/dev/null; then
        cmd=(curl -fSL --insecure --progress-bar --connect-timeout "$timeout" --speed-limit 10240 --speed-time 30 -o)
    elif command -v wget >/dev/null; then
        cmd=(wget -q --show-progress --tries=1 --timeout="$timeout" --read-timeout=30 -O)
    else
        error "未安装 curl 或 wget，无法下载文件"
    fi
    [[ ! -d "$dest" ]] || error "下载目标是目录: $dest"
    tmp=$(mktemp "${dest}.part.XXXXXX") || error "无法创建下载临时文件: $dest"
    trap 'rm -f -- "$tmp"' EXIT
    for ((round=1; round<=10#$rounds; round++)); do
        for candidate in "$@"; do
            url=$(resolve_download_url "$candidate") || continue
            info "下载 [$round/$rounds] $url" >&2
            : > "$tmp" || error "无法写入下载临时文件: $tmp"
            if ! "${cmd[@]}" "$tmp" "$url"; then
                warn "下载失败: $url"
            elif ! archive_valid "$tmp" "$dest"; then
                warn "文件不完整或格式错误: $url"
            else
                mv -f -- "$tmp" "$dest" || error "无法保存下载文件: $dest"
                printf '%s\n' "$url"
                return 0
            fi
        done
        if (( round < 10#$rounds )); then sleep 3; fi
    done
    error "所有下载地址均失败: $dest"
)

# 参数: URL 目标路径 [备用 URL ...]。
download() {
    local url="$1" dest="$2"
    shift 2
    download_mirrored direct "$url" "$dest" "$@"
}

# 参数: 镜像组 相对路径 目标路径。DOWNLOAD_URL 仅记录本次实际下载成功的地址。
download_mirrored() {
    local group="$1" path="$2" dest="$3" urls=()
    shift 3
    DOWNLOAD_URL=""
    if archive_valid "$dest"; then
        info "已存在: $dest，跳过下载" >&2
        return 0
    fi
    if [[ "$group" != direct ]]; then
        init_network
    fi
    get_mirrors "$group" "$path" urls
    # shellcheck disable=SC2034  # crossbuild/build.py 读取此变量写入构建清单。
    DOWNLOAD_URL=$(download_from_urls "$dest" "${urls[@]}" "$@") || return 1
}
