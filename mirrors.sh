#!/usr/bin/env bash
# 各组件只列出能提供相同归档的来源。Git 仓库不随网络区域切换。
DEFAULT_MIRROR=mirrors.bfsu.edu.cn

# 参数: 来源组、相对路径、接收 URL 列表的数组名。只计算地址，不探测网络。
get_mirrors() {
    local group="$1" path="$2" file="${2##*/}" ver url
    local -n _urls="$3"
    local -a cn=() global=() ordered
    local bfsu="https://$DEFAULT_MIRROR" tuna=https://mirrors.tuna.tsinghua.edu.cn
    local nju=https://mirrors.nju.edu.cn
    local macports="$nju/macports/distfiles"
    local gentoo="gentoo/distfiles/{gentoo_dir}/$file"
    ver="${file#"$group"-}"
    ver="${ver%.tar.*}"

    case "$group" in
        direct) _urls=("$path"); return 0 ;;
        gnu)
            cn=("$bfsu/gnu/$path" "$tuna/gnu/$path")
            global=("https://ftp.gnu.org/gnu/$path" "https://mirrors.kernel.org/gnu/$path") ;;
        kernel)
            cn=("$bfsu/kernel/$path" "$tuna/kernel/$path")
            global=("https://cdn.kernel.org/pub/linux/kernel/$path" "https://www.kernel.org/pub/linux/kernel/$path") ;;
        musl-index)
            cn=("$macports/musl/")
            global=("https://git.musl-libc.org/cgit/musl/refs/tags") ;;
        newlib-index)
            cn=("$nju/sourceware/newlib/")
            global=("https://sourceware.org/pub/newlib/") ;;
        qemu|qemu-index)
            cn=("$macports/qemu/$file")
            global=("https://download.qemu.org/$file") ;;
        newlib)
            cn=("$nju/sourceware/newlib/$file" "$tuna/$gentoo")
            global=("https://sourceware.org/pub/newlib/$file" "https://mirrors.kernel.org/sourceware/newlib/$file") ;;
        isl)
            cn=("$nju/sourceware/gcc/infrastructure/$file" "$macports/isl/$file")
            global=("https://gcc.gnu.org/pub/gcc/infrastructure/$file" "https://libisl.sourceforge.io/$file") ;;
        llvm)
            ver="${file#llvm-project-}"
            cn=("$macports/llvm/$file")
            global=("https://github.com/llvm/llvm-project/releases/download/llvmorg-${ver%.src.tar.xz}/$file"
                    "https://distfiles.macports.org/llvm/$file") ;;
        busybox)
            cn=("$tuna/$gentoo" "$bfsu/$gentoo")
            global=("https://busybox.net/downloads/$file" "https://sources.buildroot.net/busybox/$file") ;;
        musl)
            cn=("$macports/musl/$file" "$tuna/$gentoo")
            global=("https://musl.libc.org/releases/$file" "https://sources.buildroot.net/musl/$file") ;;
        zlib)
            # 原地址 https://github.com/madler/zlib/releases/download/v$ver/zlib-$ver.tar.gz 与当前缓存格式不同。
            cn=("$macports/zlib/$file" "$tuna/$gentoo")
            global=("https://github.com/madler/zlib/releases/download/v$ver/$file" "https://distfiles.macports.org/zlib/$file") ;;
        gzip)
            cn=("$bfsu/gnu/gzip/$file" "$tuna/gnu/gzip/$file")
            global=("https://ftp.gnu.org/gnu/gzip/$file" "https://mirrors.kernel.org/gnu/gzip/$file") ;;
        bzip2|xz|pigz)
            cn=("$macports/$group/$file" "$tuna/$gentoo")
            case "$group" in
                bzip2) global=("https://sourceware.org/pub/bzip2/$file") ;;
                xz)    global=("https://github.com/tukaani-project/xz/releases/download/v$ver/$file") ;;
                pigz)  global=("https://zlib.net/pigz/$file") ;;
            esac
            global+=("https://distfiles.macports.org/$group/$file") ;;
        libdeflate|brotli|7zip|lzbench)
            local project tag="v$ver"
            case "$group" in
                libdeflate) project=ebiggers/libdeflate ;;
                brotli)     project=google/brotli ;;
                7zip)       project=ip7z/7zip; tag="$ver" ;;
                lzbench)    project=inikep/lzbench ;;
            esac
            cn=("$tuna/$gentoo" "$bfsu/$gentoo")
            global=("https://github.com/$project/archive/refs/tags/$tag.tar.gz"
                    "https://codeload.github.com/$project/tar.gz/refs/tags/$tag") ;;
        mbw)
            local debian="debian/pool/main/m/mbw/mbw_${ver}.orig.tar.gz"
            cn=("$bfsu/$debian" "$tuna/$debian")
            global=("https://github.com/raas/mbw/archive/refs/tags/v$ver.tar.gz" "https://deb.debian.org/$debian") ;;
        sqlite3)
            cn=("$macports/sqlite3/$file")
            global=("https://sqlite.org/2026/$file" "https://distfiles.macports.org/sqlite3/$file") ;;
        strace)
            cn=("$tuna/$gentoo" "$bfsu/$gentoo")
            global=("https://strace.io/files/$ver/$file") ;;
        stress-ng)
            cn=("$macports/stress-ng/$file")
            global=("https://github.com/ColinIanKing/stress-ng/archive/refs/tags/V$ver.tar.gz"
                    "https://distfiles.macports.org/stress-ng/$file") ;;
        memtester)
            cn=("$macports/memtester/$file")
            global=("https://pyropus.ca/software/memtester/old-versions/$file"
                    "https://distfiles.macports.org/memtester/$file") ;;
        iperf3)
            cn=("$macports/iperf3/$file")
            global=("https://downloads.es.net/pub/iperf/$file" "https://distfiles.macports.org/iperf3/$file") ;;
        jemalloc)
            cn=("$macports/jemalloc/$file")
            global=("https://github.com/jemalloc/jemalloc/releases/download/$ver/$file") ;;
        lz4|zlib-ng|snappy|zstd|flex)
            cn=("$tuna/$gentoo" "$bfsu/$gentoo")
            case "$group" in
                lz4)     global=("https://github.com/lz4/lz4/archive/refs/tags/v$ver.tar.gz") ;;
                zlib-ng) global=("https://github.com/zlib-ng/zlib-ng/archive/refs/tags/$ver.tar.gz") ;;
                snappy)  global=("https://github.com/google/snappy/archive/refs/tags/$ver.tar.gz") ;;
                zstd)    global=("https://github.com/facebook/zstd/releases/download/v$ver/$file") ;;
                flex)    global=("https://github.com/westes/flex/releases/download/v$ver/$file") ;;
            esac ;;
        *) error "未知镜像组: $group" ;;
    esac

    _urls=()
    # 显式指定的镜像使用国内首选站点的目录布局，相同地址只尝试一次。
    local first=""
    if [[ -n "${MIRROR:-}" ]]; then
        first="https://$MIRROR/${cn[0]#https://*/}"
        _urls+=("$first")
    fi
    if [[ "${CN:-1}" == 0 ]]; then
        ordered=("${global[@]}" "${cn[@]}")
    else
        ordered=("${cn[@]}" "${global[@]}")
    fi
    for url in "${ordered[@]}"; do
        [[ "$url" == "$first" ]] || _urls+=("$url")
    done
}
