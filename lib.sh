#!/usr/bin/env bash
# Common library for cross compiler build scripts

# 颜色定义（非终端时禁用颜色）
if [[ -t 1 ]]; then
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    BLUE='\033[0;34m'
    YELLOW='\033[0;33m'
    CYAN='\033[0;36m'
    NC='\033[0m'
else
    RED='' GREEN='' BLUE='' YELLOW='' CYAN='' NC=''
fi

# 输出函数（默认显示本地日期时间，LOG_TIMESTAMP=0 可关闭）
_log() {
    local color="$1" level="$2" timestamp=""
    shift 2
    if [[ "${LOG_TIMESTAMP:-1}" != 0 ]]; then
        timestamp="$(date '+[%Y-%m-%d %H:%M:%S] ')"
    fi
    echo -e "${timestamp}${color}[${level}]${NC} $*"
}

error() { _log "$RED" ERROR "$@" >&2; exit 1; }
info()  { _log "$CYAN" INFO "$@"; }
step()  { _log "$GREEN" STEP "$@"; }
ok()    { _log "$BLUE" OK "$@"; }
warn()  { _log "$YELLOW" WARN "$@" >&2; }

# 校验带值选项，避免缺值或误把下一选项作为值；保留显式空值（如 --runtimes ""）。
require_option_value() {
    [[ $# -ge 2 && "$2" != --* && "$2" != -[[:alpha:]]* ]] \
        || error "选项 $1 缺少参数值"
}

# 只检查正整数，不限制用户手动指定的并发上限。
require_positive_integer() {
    [[ "${2:-}" =~ ^0*[1-9][0-9]*$ ]] || error "$1 必须为正整数: ${2:-<空>}"
}

# 跨平台 CPU 线程数检测 (可被各脚本直接使用)
JOBS=${JOBS:-$(nproc 2>/dev/null || sysctl -n hw.logicalcpu_max 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}

# 组件版本默认值集中在 versions.env, 那里用 ${VAR:-默认值} 写法, 所以直接 source 即可:
# 已设置的环境变量原样保留, 未设置或为空则取默认值。
# 优先级: 命令行参数 > 环境变量 > versions.env
# (各脚本在 source lib.sh 之后才解析命令行, 那里的直接赋值会覆盖此处结果)
_lib_dir=$(dirname "${BASH_SOURCE[0]}")
source "$_lib_dir/versions.env" || error "无法加载默认版本"
source "$_lib_dir/mirrors.sh" || error "无法加载镜像配置"
source "$_lib_dir/download.sh" || error "无法加载下载函数"
unset _lib_dir

# 传递命令行设置的首选站点给 prepare-gcc.sh 等子进程。
export MIRROR

# 捕获错误并提示
setup_error_trap() {
    trap 'error "错误发生在脚本第 ${LINENO} 行，详细信息请查看日志。"; exit 1' ERR
}

# 校验源码引用：分支、标签、显式 refs/... 或完整提交 SHA。
git_validate_ref() {
    local ref="$1"
    [[ -z "$ref" || "$ref" == HEAD ]] && return 0
    [[ "$ref" =~ ^([0-9a-fA-F]{40}|[0-9a-fA-F]{64})$ ]] && return 0
    [[ "$ref" != -* ]] || error "无效的 Git 引用: $ref"
    git check-ref-format --allow-onelevel "$ref" >/dev/null 2>&1 \
        || error "无效的 Git 引用: $ref（提交请使用完整 SHA）"
}

# Git 版本参数解析：解析 "git[:REF]" 格式。
# 输出变量: _GIT_REF
parse_git_ver() {
    local ver="${1:-}"
    _GIT_REF=""
    case "$ver" in
        git) return 0 ;;
        git:*) _GIT_REF="${ver#git:}" ;;
        *) error "无效的 Git 版本参数: $ver" ;;
    esac
    [[ -n "$_GIT_REF" ]] || error "Git 引用不能为空: $ver"
    command -v git >/dev/null 2>&1 || error "git 未安装，无法校验源码引用"
    git_validate_ref "$_GIT_REF"
}

# 把远端引用映射到本仓库缓存，分支与标签使用独立命名空间。
git_source_cache_ref() {
    case "$1" in
        refs/heads/*) printf '%s\n' "refs/remotes/origin/${1#refs/heads/}" ;;
        refs/tags/*) printf '%s\n' "$1" ;;
        *) printf '%s\n' "refs/cross-gcc/cache/$1" ;;
    esac
}

# 解析请求的引用。输出 _GIT_SOURCE_REF、_GIT_SOURCE_OID、_GIT_SOURCE_FETCH。
# 命名引用每次查询远端；完整提交 SHA 可直接复用本地对象。
git_resolve_source_ref() {
    local repo="$1" url="$2" requested="$3"
    local remote_lines oid name branch="" tag=""
    _GIT_SOURCE_REF="$requested"
    _GIT_SOURCE_OID=""
    _GIT_SOURCE_FETCH=true

    if [[ "$requested" =~ ^([0-9a-fA-F]{40}|[0-9a-fA-F]{64})$ ]]; then
        _GIT_SOURCE_REF="$(printf '%s' "$requested" | tr 'A-F' 'a-f')"
        if [[ -e "$repo/.git" ]] && \
            [[ "$(git -C "$repo" cat-file -t "$_GIT_SOURCE_REF" 2>/dev/null || true)" == commit ]]; then
            _GIT_SOURCE_OID="$_GIT_SOURCE_REF"
            _GIT_SOURCE_FETCH=false
        else
            _GIT_SOURCE_OID="$_GIT_SOURCE_REF"
        fi
        return 0
    fi

    if [[ "$requested" == HEAD ]]; then
        remote_lines="$(retry_network git ls-remote --symref -- "$url" HEAD)" || error "无法查询远端默认分支"
        while IFS=$'\t' read -r oid name; do
            [[ "$name" == HEAD ]] || continue
            if [[ "$oid" == 'ref: '* ]]; then
                _GIT_SOURCE_REF="${oid#ref: }"
            else
                _GIT_SOURCE_OID="$oid"
            fi
        done <<< "$remote_lines"
    else
        if [[ "$requested" == refs/* ]]; then
            remote_lines="$(retry_network git ls-remote --refs -- "$url" "$requested")" || error "无法查询 Git 引用: $requested"
        else
            remote_lines="$(retry_network git ls-remote --refs -- "$url" "refs/heads/$requested" "refs/tags/$requested")" \
                || error "无法查询 Git 引用: $requested"
        fi
        while IFS=$'\t' read -r oid name; do
            if [[ "$requested" == refs/* ]]; then
                if [[ "$name" == "$requested" ]]; then _GIT_SOURCE_OID="$oid"; fi
            elif [[ "$name" == "refs/heads/$requested" ]]; then
                branch="$oid"
            elif [[ "$name" == "refs/tags/$requested" ]]; then
                tag="$oid"
            fi
        done <<< "$remote_lines"
        if [[ "$requested" != refs/* ]]; then
            [[ -z "$branch" || -z "$tag" ]] \
                || error "分支和标签同名: $requested，请使用 refs/heads/$requested 或 refs/tags/$requested"
            if [[ -n "$branch" ]]; then
                _GIT_SOURCE_REF="refs/heads/$requested"
                _GIT_SOURCE_OID="$branch"
            elif [[ -n "$tag" ]]; then
                _GIT_SOURCE_REF="refs/tags/$requested"
                _GIT_SOURCE_OID="$tag"
            fi
        fi
    fi
    [[ "$_GIT_SOURCE_OID" =~ ^([0-9a-fA-F]{40}|[0-9a-fA-F]{64})$ ]] \
        || error "远端 Git 引用不存在或仓库为空: $requested"
    git_validate_ref "$_GIT_SOURCE_REF"

}

# 获取 Git 源码并检验缓存身份；以 detached HEAD 构建可复现快照。
# 参数: url dest [depth] [ref] [recursive]
# 子 shell 隔离 Git 环境和清理 trap，避免影响调用方。
git_clone() (
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
    local url="${1:-}" dest="${2:-}" depth="${3:-1}" ref="${4:-}" recursive="${5:-false}"
    [[ $# -le 5 ]] || error "git_clone 参数过多: url dest [depth] [ref] [recursive]"
    [[ -n "$url" && "$url" != -* && -n "$dest" && "$dest" != -* ]] || error "Git 地址和源码目录不能为空或以选项开头"
    [[ "$depth" =~ ^[1-9][0-9]*$ ]] || error "Git 浅克隆深度必须为正整数: $depth"
    [[ "$recursive" == true || "$recursive" == false ]] || error "无效的 Git recursive 参数: $recursive"
    command -v git >/dev/null 2>&1 || error "git 未安装，无法获取源码"
    git_validate_ref "$ref"

    local parent base lock_dir temp_repo="" temp_state="" work_repo current="" commit="" state_file
    local requested="${ref:-HEAD}" new_repo=false
    parent="$(dirname "$dest")"
    base="$(basename "$dest")"
    mkdir -p "$parent" || error "无法创建源码父目录: $parent"
    parent="$(cd "$parent" && pwd -P)" || error "无法解析源码父目录"
    dest="$parent/$base"
    # 符号链接别名也使用实际工作树路径的同一把锁。
    if [[ -d "$dest" ]]; then
        dest="$(cd "$dest" && pwd -P)" || error "无法解析源码目录: $dest"
        parent="$(dirname "$dest")"
        base="$(basename "$dest")"
    fi
    lock_dir="${dest}.git-lock"
    mkdir "$lock_dir" 2>/dev/null \
        || error "源码目录正在使用或遗留锁尚未清理: $lock_dir"
    git_source_cleanup() {
        [[ -z "$temp_state" ]] || rm -f -- "$temp_state"
        if [[ -n "$temp_repo" ]]; then
            assert_safe_to_delete "$temp_repo"
            rm -rf -- "$temp_repo"
        fi
        rmdir "$lock_dir" 2>/dev/null || true
    }
    trap git_source_cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP

    if [[ -e "$dest" || -L "$dest" ]]; then
        [[ -d "$dest" && -e "$dest/.git" ]] || error "源码缓存不是 Git 工作树: $dest"
        local top origin
        top="$(git -C "$dest" rev-parse --show-toplevel 2>/dev/null)" || error "无效的 Git 源码缓存: $dest"
        [[ "$(cd "$dest" && pwd -P)" == "$(cd "$top" && pwd -P)" ]] || error "源码目录必须是 Git 工作树根目录: $dest"
        origin="$(git -C "$dest" config --get remote.origin.url)" || error "源码缓存缺少 origin: $dest"
        [[ "$origin" == "$url" ]] || error "源码缓存的 origin 与请求地址不一致: $dest，请使用独立源码目录"
        work_repo="$dest"
        current="$(git -C "$work_repo" rev-parse --verify 'HEAD^{commit}' 2>/dev/null)" \
            || error "源码缓存没有有效提交: $dest"
        state_file="$(git -C "$work_repo" rev-parse --absolute-git-dir)/cross-gcc-source"
        [[ ! -e "$state_file" || -f "$state_file" ]] || error "源码缓存记录不是普通文件: $state_file"
    else
        new_repo=true
        temp_repo="$(mktemp -d "$parent/.${base}.git.XXXXXX")" || error "无法创建 Git 源码临时目录"
        work_repo="$temp_repo"
    fi

    git_resolve_source_ref "$work_repo" "$url" "$requested"
    if [[ "$new_repo" == true ]]; then
        local object_format=sha1
        [[ ${#_GIT_SOURCE_OID} -eq 64 ]] && object_format=sha256
        git init --quiet --object-format="$object_format" "$work_repo" || error "初始化源码缓存失败"
        git -C "$work_repo" remote add origin "$url" || error "设置源码 origin 失败"
    fi
    local cache_ref
    cache_ref="$(git_source_cache_ref "$_GIT_SOURCE_REF")"
    if [[ "$_GIT_SOURCE_FETCH" == true ]]; then
        info "获取 Git 引用: $requested ($dest)"
        retry_network git -C "$work_repo" fetch --depth "$depth" --no-tags -- origin "+${_GIT_SOURCE_REF}:${cache_ref}" \
            || error "获取 Git 引用失败: $requested（完整 SHA 需由远端允许抓取）"
    fi
    if [[ "$requested" =~ ^([0-9a-fA-F]{40}|[0-9a-fA-F]{64})$ ]]; then
        commit="$(git -C "$work_repo" rev-parse --verify "${_GIT_SOURCE_REF}^{commit}" 2>/dev/null)" || error "SHA 不是有效提交: $requested"
        [[ "$commit" == "$_GIT_SOURCE_REF" ]] || error "完整 SHA 必须直接指向提交: $requested"
    else
        commit="$(git -C "$work_repo" rev-parse --verify "${cache_ref}^{commit}" 2>/dev/null)" || error "Git 引用没有指向提交: $requested"
    fi
    if [[ "$current" != "$commit" ]]; then
        git -C "$work_repo" diff --quiet --ignore-submodules=untracked && \
            git -C "$work_repo" diff --cached --quiet --ignore-submodules=untracked \
            || error "源码有已跟踪的本地修改，拒绝切换提交: $dest"
        git -C "$work_repo" checkout --detach "$commit" || error "切换源码提交失败: $dest（请检查未跟踪文件冲突）"
    fi
    if [[ "$requested" == HEAD && "$_GIT_SOURCE_REF" == refs/heads/* ]]; then
        git -C "$work_repo" symbolic-ref refs/remotes/origin/HEAD "$cache_ref" || error "更新远端默认分支记录失败"
    fi

    if [[ "$recursive" == true ]]; then
        git -C "$work_repo" submodule sync --recursive && \
            retry_network git -C "$work_repo" submodule update --init --recursive --checkout --depth "$depth" \
            || error "同步 Git 子模块失败: $dest"
    fi
    state_file="$(git -C "$work_repo" rev-parse --absolute-git-dir)/cross-gcc-source"
    temp_state="$(mktemp "${state_file}.XXXXXX")" || error "无法记录源码提交"
    printf '%s\n%s\n' "$requested" "$commit" > "$temp_state" || error "写入源码提交记录失败"
    mv -f -- "$temp_state" "$state_file" || error "保存源码提交记录失败"
    temp_state=""
    if [[ "$new_repo" == true ]]; then
        [[ ! -e "$dest" && ! -L "$dest" ]] || error "源码目标目录已被创建: $dest"
        mv -- "$temp_repo" "$dest" || error "保存 Git 源码缓存失败: $dest"
        temp_repo=""
    fi
    info "Git 源码: $requested -> $commit ($dest)"
)

# 先解压到同级临时目录，tar 成功后再原子移动到原有源码目录。
# 参数: archive dest；归档顶层目录名沿用各脚本原有约定。
extract_source_archive() (
    local archive="$1" dest="$2" temp_dir="" lock_dir="${2}.extract-lock"
    local parent name
    parent="$(dirname "$dest")"
    name="$(basename "$dest")"
    mkdir -p "$parent" || error "无法创建源码父目录: $parent"
    mkdir "$lock_dir" 2>/dev/null || error "源码目录正在解压或遗留锁尚未清理: $lock_dir"
    source_archive_cleanup() {
        if [[ -n "$temp_dir" ]]; then
            assert_safe_to_delete "$temp_dir"
            rm -rf -- "$temp_dir"
        fi
        rmdir "$lock_dir" 2>/dev/null || true
    }
    trap source_archive_cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    if [[ -d "$dest" ]]; then
        info "$dest 已解压"
        return 0
    fi
    temp_dir="$(mktemp -d "$parent/.extract.XXXXXX")" || error "无法创建源码解压临时目录"
    tar -xf "$archive" -C "$temp_dir" || error "解压失败: $archive"
    mv -- "$temp_dir/$name" "$dest" || error "无法发布源码目录: $dest"
)

# 获取源码：git 版本克隆，release 版本追加到全局 dl_files 下载列表
# 参数: ver src_dir git_url 镜像组/相对路径
fetch_source() {
    local ver=$1
    local src_dir=$2
    local git_url=$3
    local archive=$4

    if [[ "$ver" == git* ]]; then
        parse_git_ver "$ver"
        git_clone "$git_url" "$src_dir" 1 "$_GIT_REF"
    else
        dl_files+=("$archive")
    fi
}

# 下载 dl_files 中的所有归档
# 参数: download_dir
download_dl_files() {
    local download_dir="$1"
    local archive
    for archive in "${dl_files[@]}"; do
        download_mirrored "${archive%%/*}" "${archive#*/}" "$download_dir/${archive##*/}" || return 1
    done
}

# 解压 dl_files 中的所有归档 (解压目录名为去掉 .tar.* 后缀的文件名)
# 参数: download_dir src_dir
extract_dl_files() {
    local download_dir="$1"
    local src_dir="$2"
    local archive filename srcdir
    for archive in "${dl_files[@]}"; do
        filename="${archive##*/}"
        info "解压: ${filename}"
        srcdir="$src_dir/${filename%.tar*}"
        if [[ -d "$srcdir" ]]; then
            info "$srcdir 已解压"
        else
            extract_source_archive "$download_dir/$filename" "$srcdir"
        fi
    done
}

# 将目录变量规范化为绝对路径并创建 (先 mkdir 保证 realpath 不会因路径不存在而失败)
# 参数: 目录变量名列表 (通过间接引用读写调用方变量)
canonicalize_dirs() {
    local var
    for var in "$@"; do
        mkdir -p "${!var}"
        printf -v "$var" '%s' "$(realpath "${!var}")"
    done
}

# 打印构建日志中的错误上下文
print_build_error_context() {
    local log_file="$1"
    local error_lines
    # 未匹配或 head 截断导致的 SIGPIPE 不应中断后续错误报告。
    error_lines=$(grep -n -C2 -E "fatal error|: error:|undefined reference to|ld: error:|collect2: error:|CMake Error|Traceback \(most recent call last\):|ModuleNotFoundError|No such file or directory" "$log_file" | head -50) || true
    if [[ -n "$error_lines" ]]; then
        warn "--- 关键错误行 ---"
        echo "$error_lines" >&2
    fi
    warn "--- 日志末尾 ---"
    tail -20 "$log_file" >&2 || true
    warn "---"
}

# 将命令渲染为可直接粘贴到终端复现的一行
# 只给确实需要的参数加引号 (含空格/引号/通配符等), 否则原样输出以保持可读
format_cmd() {
    local out="" a
    for a in "$@"; do
        if [[ -n "$a" && "$a" != *[!A-Za-z0-9_./=:,+-]* ]]; then
            out+="$a "
        else
            out+="$(printf '%q' "$a") "
        fi
    done
    printf '%s' "${out% }"
}

# 构建函数
build_step() {
    local name=$1
    local log_dir=$2
    mkdir -p "$log_dir"
    shift 2

    local log_file="${log_dir}/${name}.log"
    # 打印成可直接粘贴复现的形式。cwd 必须带上: 多数调用方会先 cd 到构建目录,
    # 而 cmake/configure 就地生成产物, 少了 cwd 这条命令没法复现。
    local repro="(cd $(format_cmd "$PWD") && $(format_cmd "$@"))"
    step "执行: $repro"
    if "$@" 2>&1 | cat > "$log_file"; then
        ok "${name} 成功"
    else
        print_build_error_context "$log_file"
        # 失败点距离上面那行"执行:"可能隔着上千行输出, 这里再打印一次
        warn "复现: $repro"
        error "${name} 失败，详见 $log_file"
    fi
}

# 由各 GCC 入口选择目标和组件，工作目录的变化只在子进程内生效。
build_binutils() (
    local src=$1 build=$2 logs=$3 static=$4
    shift 4
    local configure_args=("$@") make_args=()
    if [[ $static == true ]]; then
        configure_args+=(--disable-shared)
        make_args=(LDFLAGS=-all-static)
    fi

    step "=== 构建 Binutils ==="
    mkdir -p "$build"
    cd "$build" || error "无法进入构建目录: $build"
    build_step configure "$logs" "$src/configure" "${configure_args[@]}"
    # libtool 需要 -all-static，但 configure 直接调用 gcc，不认识此选项。
    if [[ $static == true ]]; then
        build_step configure-host "$logs" make -j"$JOBS" configure-host
    fi
    build_step build "$logs" make -j"$JOBS" "${make_args[@]}"
    build_step install "$logs" make install-strip "${make_args[@]}"
)

# 两种启动包共用以下配置，可通过附加参数指定更多内建项。
configure_kernel_builtins() {
    local src="$1" build="$2" arch="$3" cross="$4" logs="$5"
    shift 5
    local option
    local config_args=()
    local builtin_options=(
        PCI VIRTIO_MENU VIRTIO_PCI VIRTIO_MMIO VIRTIO_MMIO_CMDLINE_DEVICES
        BLOCK BLK_DEV VIRTIO_BLK BLK_DEV_NVME BLK_DEV_LOOP
        SCSI BLK_DEV_SD SCSI_LOWLEVEL SCSI_VIRTIO
        NET INET PACKET NETDEVICES NET_CORE TUN VIRTIO_NET VIRTIO_CONSOLE
        NETWORK_FILESYSTEMS NET_9P NET_9P_VIRTIO 9P_FS
        HW_RANDOM HW_RANDOM_VIRTIO VIRTIO_BALLOON
        FUSE_FS VIRTIO_FS VSOCKETS VIRTIO_VSOCKETS
        DRM DRM_VIRTIO_GPU DRM_VIRTIO_GPU_KMS
        EXT4_FS EXT4_FS_POSIX_ACL OVERLAY_FS
        FAT_FS VFAT_FS NLS NLS_CODEPAGE_437 NLS_ISO8859_1 NLS_UTF8
        MISC_FILESYSTEMS SQUASHFS SQUASHFS_ZLIB SQUASHFS_XZ SQUASHFS_ZSTD
        BLK_DEV_INITRD RD_ZSTD BINFMT_MISC SYSVIPC POSIX_MQUEUE IKCONFIG IKCONFIG_PROC
        "$@"
    )
    if [[ "$arch" == arm64 || "$arch" == riscv ]]; then
        builtin_options+=(PCI_HOST_GENERIC)
    fi
    if grep -q '^config VIRTIO_RTC$' "$src/drivers/virtio/Kconfig"; then
        builtin_options+=(RTC_CLASS POSIX_TIMERS PTP_1588_CLOCK VIRTIO_RTC VIRTIO_RTC_CLASS VIRTIO_RTC_PTP)
    else
        warn "Linux 源码未提供 VirtIO RTC，跳过该驱动"
    fi

    info "配置启动包内建驱动和文件系统"
    for option in "${builtin_options[@]}"; do
        config_args+=(-e "$option")
    done
    "$src/scripts/config" --file "$build/.config" "${config_args[@]}" || error "写入内核内建配置失败"
    build_step "kernel_builtin_config" "$logs" \
        "${MAKE:-make}" -C "$src" O="$build" ARCH="$arch" CROSS_COMPILE="$cross" olddefconfig
    for option in "${builtin_options[@]}"; do
        grep -qx "CONFIG_$option=y" "$build/.config" \
            || error "CONFIG_$option 未能设为内建，请检查内核配置依赖"
    done
}

# 解析编译前缀。末尾的 "-" 属于文件名前缀，目录切换前只对其父目录取绝对路径。
resolve_cross_compile() {
    local -n prefix=$1
    local arch=$2 toolchain=$3 target=$4 dir
    if [[ -n $toolchain || -n $target ]]; then
        [[ -z $prefix ]] || error "--cross-compile 与 --toolchain-dir/--target 不能同时使用"
        [[ -n $toolchain && -n $target ]] || error "--toolchain-dir 和 --target 必须同时使用"
        [[ ${target%%-*} == "$arch" ]] || error "--target 与 --arch 不匹配: $target / $arch"
        prefix="$toolchain/bin/$target-"
    fi
    [[ -n $prefix ]] || error "必须指定 --cross-compile 或 --toolchain-dir/--target"
    if [[ $prefix == */* ]]; then
        dir=$(cd -- "$(dirname "$prefix")" && pwd -P) || error "交叉编译器目录不存在: $prefix"
        prefix="$dir/${prefix##*/}"
    fi
    command -v "${prefix}gcc" >/dev/null || error "找不到交叉编译器: ${prefix}gcc"
}

# 从实际编译器和目标头文件读取版本，避免混用滚动发布中其他批次的版本说明。
toolchain_versions() {
    local prefix=$1 toolchain=$2 gcc_ver ld_ver glibc_ver target
    target=$("${prefix}gcc" -dumpmachine) || return 1
    gcc_ver=$("${prefix}gcc" -dumpfullversion) || return 1
    ld_ver=$("${prefix}ld" -v) || return 1
    printf 'Toolchain      : %s\nGCC            : %s\nbinutils       : %s\n' "$toolchain" "$gcc_ver" "${ld_ver##* }"
    if [[ $target == *-linux-gnu ]]; then
        glibc_ver=$("${prefix}gcc" -dM -E -include features.h - </dev/null |
            awk '$2 == "__GLIBC__" { major = $3 }
                 $2 == "__GLIBC_MINOR__" { minor = $3 }
                 END { if (major == "" || minor == "") exit 1; print major "." minor }') || return 1
        echo "glibc          : $glibc_ver"
    fi
}

# 静态 QEMU 包的构建与独立验收共用同一份目标列表。
qemu_package_targets() {
    local -n users=$1 systems=$2 tools=$3
    users=(aarch64 i386 loongarch64 riscv32 riscv64 x86_64)
    systems=(aarch64 i386 loongarch64 riscv64 x86_64)
    tools=(qemu-img qemu-io qemu-nbd qemu-storage-daemon)
}

# QEMU 用 i386 表示整个 32 位 x86 系列，保留工具链原有的目标三元组。
qemu_arch_name() {
    case "$1" in
        i[3456]86) echo i386 ;;
        *)         echo "$1" ;;
    esac
}

# 先查指定目录，再查 PATH，同一位置兼容普通名称和 -static 后缀。
find_qemu_user() {
    local name dir=${2:-} file
    name="qemu-$(qemu_arch_name "$1")"
    if [[ -n $dir ]]; then
        for file in "$dir/$name" "$dir/$name-static"; do
            if [[ -f $file && -x $file ]]; then
                realpath "$file"
                return
            fi
        done
    fi
    type -P "$name" || type -P "$name-static"
}

# 内核、UAPI 头文件和外部模块共用 Kbuild 架构名。
kernel_arch_name() {
    case "$1" in
        riscv64|riscv32)         echo riscv ;;
        aarch64)                 echo arm64 ;;
        x86_64|i686)             echo x86 ;;
        loongarch64|loongarch32) echo loongarch ;;
        mips*)                   echo mips ;;
        *)                       echo "$1" ;;
    esac
}

# ARCH=x86 的 defconfig 会根据宿主机位宽选择配置，交叉编译时显式指定目标。
kernel_defconfig_target() {
    case "$1" in
        i686)   echo i386_defconfig ;;
        x86_64) echo x86_64_defconfig ;;
        *)      echo defconfig ;;
    esac
}

# 构建目标与 QEMU 加载的镜像名保持一致。
kernel_image_name() {
    case "$1" in
        x86_64|i686|x86)                     echo bzImage ;;
        aarch64|arm64|riscv64|riscv32|riscv) echo Image ;;
        arm)                                 echo zImage ;;
        *)                                   echo vmlinux ;;
    esac
}

# 启动脚本与冒烟测试共用机器、CPU 和串口的默认值。
qemu_boot_defaults() {
    local -n _machine=$2 _cpu=$3 _console=$4
    _machine=virt
    _console=ttyS0
    case "$1" in
        i686)        _machine=q35; _cpu=qemu32 ;;
        x86_64)      _machine=q35; _cpu=Haswell ;;
        aarch64)     _cpu=neoverse-n2; _console=ttyAMA0 ;;
        riscv64)     _cpu=rva23s64 ;;
        loongarch64) _cpu=la464 ;;
        *) error "不支持的启动包架构: $1" ;;
    esac
}

# 为启动包生成独立的宿主机脚本，固定目标架构和包内镜像名。
write_qemu_boot_script() {
    local arch="$1" bundle="$2" machine cpu kernel console
    qemu_boot_defaults "$arch" machine cpu console
    kernel=$(kernel_image_name "$arch")
    [[ -s "$bundle/boot/$kernel" && -s "$bundle/boot/initrd.cpio" ]] || error "启动包的 boot/ 缺少 $kernel 或 initrd.cpio"

    cat > "$bundle/boot.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail

cd -- "\$(dirname -- "\${BASH_SOURCE[0]}")"
cmdline="console=$console"
# 无参数时进入交互 shell，传入命令时由客户机 /init 执行后关机。
if (( \$# )); then
    cmdline+=" -- \$*"
fi
exec qemu-system-$(qemu_arch_name "$arch") -M $machine -cpu $cpu -m 1G -nographic -no-reboot -nic none \\
    -kernel boot/$kernel -initrd boot/initrd.cpio -append "\$cmdline"
EOF
    chmod 755 "$bundle/boot.sh"
}

# 危险路径护栏：校验目标目录可安全执行 rm -rf
# 拒绝空值、根目录、家目录及常见共享/系统目录，避免 --fresh 误删无关文件
# 用法: assert_safe_to_delete "$dir"
assert_safe_to_delete() {
    local target="$1"
    if [[ -z "$target" ]]; then
        error "拒绝删除空路径"
    fi

    local abs
    if command -v realpath >/dev/null 2>&1; then
        abs="$(realpath -m "$target")"
    else
        abs="$target"
    fi
    # 去除末尾斜杠（根目录 / 除外）
    [[ "$abs" != "/" ]] && abs="${abs%/}"

    local danger
    for danger in "/" "/usr" "/usr/local" "/bin" "/sbin" "/lib" "/lib64" "/etc" "/var" "/opt" "/boot" "/root" "${HOME%/}" "${HOME%/}/.local" "${HOME%/}/.config" "${HOME%/}/.cache"; do
        if [[ "$abs" == "$danger" ]]; then
            error "拒绝删除敏感/共享目录: $abs（--fresh 应指向独立的构建/安装目录，请为其指定专用子目录）"
        fi
    done
}

# 清理构建和日志目录
clean_build_dir() {
    local build_dir="$1"
    local log_dir="$2"
    local clean_flag="$3"

    if [[ "$clean_flag" == true ]]; then
        step "=== 清理构建目录和日志目录 ==="
        if [[ -d "$build_dir" ]]; then
            info "删除构建目录和日志目录: $build_dir $log_dir"
            assert_safe_to_delete "$build_dir"
            assert_safe_to_delete "$log_dir"
            rm -rf "$build_dir"
            rm -rf "$log_dir"
            ok "构建目录和日志目录清理完成"
        else
            warn "构建目录和日志目录不存在，跳过清理"
        fi
    fi
}

# --fresh 构建前清理：带危险路径护栏
# 参数: fresh_flag dir...
fresh_clean_dirs() {
    local fresh_flag="$1"
    shift
    if [[ "$fresh_flag" == true ]]; then
        step "=== 清理已有的 build/log/install 目录 ==="
        local d
        for d in "$@"; do
            assert_safe_to_delete "$d"
        done
        rm -rf "$@"
        mkdir -p "$@"
    fi
}

# 检测 host 是否提供某个静态库 (如 libgmp.a / libc.a)
# gcc -print-file-name 找不到时会原样回显文件名，因此只有绝对路径才算存在
# (避免当前目录下的同名文件造成误判)。
host_has_static_lib() {
    local path
    path="$(gcc -print-file-name="$1" 2>/dev/null || true)"
    [[ "$path" == /* && -f "$path" ]]
}

# 静态构建 gdb 的前置检查: gdb 14+ 依赖 GMP/MPFR，全静态链接需要它们的静态库。
# 缺失时直接失败 (而不是静默降级或自行编译)，由使用者决定如何补齐。
require_static_gdb_libs() {
    local missing=()
    host_has_static_lib libgmp.a  || missing+=(libgmp.a)
    host_has_static_lib libmpfr.a || missing+=(libmpfr.a)
    [[ ${#missing[@]} -eq 0 ]] && return 0
    error "静态构建 gdb 需要 host 提供静态库，缺失: ${missing[*]}
  DEB: 运行 ./install-prerequisites.sh (libgmp-dev/libmpfr-dev 已含静态库)
  RPM: 另需安装 gmp-static / mpfr-static
  源码方式: ./install-flex-bison.sh --with-gmp-mpfr，再按其提示导出
            LIBRARY_PATH (给 gcc 找 .a) 与 C_INCLUDE_PATH (给 gdb configure 找头文件)
  也可改用 --disable-gdb 或去掉 --static"
}

# 校验可执行文件是否为静态链接
# 静态 PIE 在 file 输出中显示为 "static-pie linked"，同样属于静态链接。
# 用法: verify_static_binaries [--require] <可执行文件路径>...
#   默认跳过不存在的路径 (便于传入 gdb/flang 等可选组件)；
#   --require 时缺失即视为失败，适合发布流程校验必备产物。
# 返回: 全部通过返回 0；存在动态链接、缺失(--require)或无任何可校验文件时返回 1。
# 构建脚本通常以 `|| true` 忽略返回值 (产物本身仍可用，只是不可跨机器拷贝)，
# 发布流程 (CI) 应把非零返回视为致命错误。
verify_static_binaries() {
    local require=false
    if [[ "${1:-}" == "--require" ]]; then
        require=true
        shift
    fi

    step "=== 校验静态链接 ==="
    local failed=0 checked=0 exe
    for exe in "$@"; do
        if [[ ! -f "$exe" ]]; then
            if [[ "$require" == true ]]; then
                warn "缺失: $exe"
                failed=$((failed + 1))
            fi
            continue
        fi
        checked=$((checked + 1))
        if file -L "$exe" 2>/dev/null | grep -qE "statically linked|static-pie linked"; then
            ok "静态: $(basename "$exe")"
        else
            warn "仍为动态链接: $exe"
            failed=$((failed + 1))
        fi
    done

    if [[ $checked -eq 0 ]]; then
        warn "未找到任何可校验的可执行文件，静态校验无效"
        return 1
    fi
    if [[ $failed -gt 0 ]]; then
        warn "共 ${failed} 项未通过静态校验，拷贝到其他机器时可能无法运行"
        return 1
    fi
    ok "已校验 ${checked} 个可执行文件，均为静态链接"
    return 0
}

# 随交叉工具链安装，用 CMake 文件自身的位置定位编译器和 sysroot。
write_cmake_toolchain() {
    local prefix="$1" target="$2" system="$3"
    cat > "$prefix/toolchain.cmake" <<EOF
set(CMAKE_SYSTEM_NAME $system)
set(CMAKE_SYSTEM_PROCESSOR ${target%%-*})
set(CMAKE_SYSROOT "\${CMAKE_CURRENT_LIST_DIR}/$target")
set(CMAKE_C_COMPILER "\${CMAKE_CURRENT_LIST_DIR}/bin/$target-gcc")
set(CMAKE_CXX_COMPILER "\${CMAKE_CURRENT_LIST_DIR}/bin/$target-g++")
set(CMAKE_ASM_COMPILER "\${CMAKE_C_COMPILER}")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
EOF
    if [[ "$system" == Generic ]]; then
        # 裸机工程通常需要自行提供启动代码和链接脚本。
        echo 'set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)' >> "$prefix/toolchain.cmake"
    else
        echo "set(CMAKE_Fortran_COMPILER \"\${CMAKE_CURRENT_LIST_DIR}/bin/$target-gfortran\")" >> "$prefix/toolchain.cmake"
    fi
}

# 打包工具链
archive_toolchain() {
    local prefix_dir="$1"
    local archive_flag="$2"

    if [[ "$archive_flag" == true ]]; then
        step "=== 打包工具链 ==="
        if [[ -d "$prefix_dir" ]]; then
            # 获取工具链目录的父目录和目录名
            local parent_dir="$(dirname "$prefix_dir")"
            local toolchain_name="$(basename "$prefix_dir")"
            local archive_name="$parent_dir/${toolchain_name}.tar.xz"

            info "打包工具链到: $archive_name"

            # 使用 tar 的 -C 选项指定工作目录，避免 cd
            if tar -cJf "$archive_name" -C "$parent_dir" "$toolchain_name" 2>/dev/null; then
                ok "工具链打包完成: $archive_name"

                # 删除原目录
                assert_safe_to_delete "$prefix_dir"
                info "删除原工具链目录: $prefix_dir"
                rm -rf "$prefix_dir"
                ok "原目录删除完成"

                echo -e "打包文件: ${GREEN}$archive_name${NC}"
            else
                error "打包失败"
            fi
        else
            warn "工具链目录不存在，跳过打包"
        fi
    fi
}
