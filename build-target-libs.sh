#!/usr/bin/env bash
set -euo pipefail

if command -v readlink >/dev/null 2>&1; then
    SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
else
    SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/$(basename "${BASH_SOURCE[0]}")"
fi
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"

source "$SCRIPT_DIR/lib.sh"

setup_error_trap

# ---------------------------------------------------------------------------
# 库定义 (声明式)
# 格式: "名称|版本|下载URL模板|构建系统|额外参数(支持引号包含空格)"
# URL 模板中 {VER} 会被替换为版本号
# ---------------------------------------------------------------------------
LIB_DEFS=(
    # 原下载地址: https://github.com/madler/zlib/releases/download/v{VER}/zlib-{VER}.tar.gz
    "zlib|1.3.2|https://mirrors.nju.edu.cn/macports/distfiles/zlib/zlib-{VER}.tar.xz|autotools|"
    # 原下载地址: https://github.com/zlib-ng/zlib-ng/archive/refs/tags/{VER}.tar.gz
    "zlib-ng|2.3.3|https://mirrors.tuna.tsinghua.edu.cn/gentoo/distfiles/{gentoo_dir}/zlib-ng-{VER}.tar.gz|cmake|-DZLIB_COMPAT=OFF -DZLIB_ENABLE_TESTS=OFF"
    # 原下载地址: https://github.com/lz4/lz4/archive/refs/tags/v{VER}.tar.gz
    "lz4|1.10.0|https://mirrors.tuna.tsinghua.edu.cn/gentoo/distfiles/{gentoo_dir}/lz4-{VER}.tar.gz|make|TARGET_OS=Linux"
    # 原下载地址: https://github.com/facebook/zstd/releases/download/v{VER}/zstd-{VER}.tar.gz
    "zstd|1.5.7|https://mirrors.tuna.tsinghua.edu.cn/gentoo/distfiles/{gentoo_dir}/zstd-{VER}.tar.gz|make|UNAME_TARGET_SYSTEM=Linux"
    # 原下载地址: https://github.com/google/snappy/archive/refs/tags/{VER}.tar.gz
    "snappy|1.2.2|https://mirrors.tuna.tsinghua.edu.cn/gentoo/distfiles/{gentoo_dir}/snappy-{VER}.tar.gz|cmake|-DSNAPPY_BUILD_TESTS=OFF -DSNAPPY_BUILD_BENCHMARKS=OFF"
    # 原下载地址: https://github.com/jemalloc/jemalloc/releases/download/{VER}/jemalloc-{VER}.tar.bz2
    "jemalloc|5.3.1|https://mirrors.nju.edu.cn/macports/distfiles/jemalloc/jemalloc-{VER}.tar.bz2|autotools|'EXTRA_CXXFLAGS=-include stdexcept'"
)

# ---------------------------------------------------------------------------
# 参数解析
# ---------------------------------------------------------------------------
TARGET=""
TOOLCHAIN_DIR=""
WORK_DIR=$(pwd)
DOWNLOAD_DIR=""
BUILD_DIR=""
LOG_DIR=""
SKIP_LIBS=""   # 逗号分隔的字符串，避免空数组在 set -u 下的兼容性问题
ONLY_LIBS=""
CLEAN_BUILD=false
LIST_ONLY=false

# 判断某个库是否应该编译
should_build() {
    local lib="$1"

    # 如果指定了 --only，则仅编译列表中的库
    if [[ -n "$ONLY_LIBS" ]]; then
        [[ ",$ONLY_LIBS," == *",$lib,"* ]] || return 1
    fi

    # 如果在 --skip 列表中，则跳过
    if [[ -n "$SKIP_LIBS" ]]; then
        [[ ",$SKIP_LIBS," != *",$lib,"* ]] || return 1
    fi

    return 0
}

# 校验用户指定的库名，支持重复选项和逗号分隔的列表。
validate_library_names() {
    local option="$1" value="$2" lib def known
    local names=()
    [[ -n "$value" && "$value" != ,* && "$value" != *, && "$value" != *,,* ]] \
        || error "$option 的库名列表不能为空或包含空项"
    IFS=',' read -ra names <<< "$value"
    for lib in "${names[@]}"; do
        known=false
        for def in "${LIB_DEFS[@]}"; do
            if [[ "${def%%|*}" == "$lib" ]]; then
                known=true
                break
            fi
        done
        [[ "$known" == true ]] || error "未知库名: $lib（$option）"
    done
}

# 从库定义字符串中解析各字段
parse_lib_def() {
    local def="$1"
    LIB_NAME="${def%%|*}";  def="${def#*|}"
    LIB_VER="${def%%|*}";   def="${def#*|}"
    LIB_URL="${def%%|*}";   def="${def#*|}"
    LIB_BUILD="${def%%|*}"; def="${def#*|}"
    LIB_EXTRA="$def"

    # 从对应的 *_VER 变量读取覆盖值；CLI 解析时直接更新该变量。
    local version_var="${LIB_NAME//-/_}_VER"
    version_var="${version_var^^}"
    LIB_VER="${!version_var:-$LIB_VER}"
    if should_build "$LIB_NAME"; then
        [[ "$LIB_VER" =~ ^[[:alnum:]][[:alnum:].+_-]*$ ]] || error "$version_var 的版本号无效: $LIB_VER"
    fi

    # 替换 URL 模板中的版本占位符
    LIB_URL="${LIB_URL//\{VER\}/$LIB_VER}"

    # 从 URL 末尾提取归档文件扩展名
    if [[ "$LIB_URL" =~ \.(tar\.[a-z0-9]+)$ ]]; then
        LIB_EXT="${BASH_REMATCH[1]}"
    else
        LIB_EXT="tar.gz"
    fi
}

usage() {
    cat <<EOF
用法: $(basename "$0") --target TARGET --toolchain-dir DIR [选项]
  --target         目标架构三元组 (例如: riscv64-linux-gnu)
  --toolchain-dir  工具链所在的根目录 (例如: ./cross-riscv64-linux-gnu)
  --work-dir       工作目录前缀 (默认: 当前目录)
  --download-dir   源码下载目录 (默认: <work-dir>/downloads)
  --build-dir      构建目录 (默认: <work-dir>/build-libs-TARGET)
  --log-dir        日志目录 (默认: <work-dir>/logs-libs-TARGET)
  --list           列出可用库、版本和构建系统
  --skip LIST      跳过指定库，支持逗号分隔和重复选项 (例如: --skip lz4,snappy)
  --only LIST      仅编译指定库，支持逗号分隔和重复选项 (例如: --only zlib,zstd)
  -j,--jobs        并行编译线程数 (默认: ${JOBS})
  --clean          构建完成后删除构建目录和日志目录
  -h,--help        显示帮助

版本覆盖选项（CLI > 对应环境变量 > 库定义中的默认版本）:
  --zlib-ver VER      zlib 版本，环境变量 ZLIB_VER
  --zlib-ng-ver VER   zlib-ng 版本，环境变量 ZLIB_NG_VER
  --lz4-ver VER       lz4 版本，环境变量 LZ4_VER
  --zstd-ver VER      zstd 版本，环境变量 ZSTD_VER
  --snappy-ver VER    snappy 版本，环境变量 SNAPPY_VER
  --jemalloc-ver VER  jemalloc 版本，环境变量 JEMALLOC_VER

示例:
  $(basename "$0") --target riscv64-linux-gnu --toolchain-dir ./cross-riscv64-linux-gnu
  $(basename "$0") --target riscv64-linux-gnu --toolchain-dir ./cross-riscv64-linux-gnu --only zlib --only zstd
  $(basename "$0") --target aarch64-linux-gnu --toolchain-dir ./cross-aarch64-linux-gnu --skip jemalloc
  $(basename "$0") --target loongarch64-linux-gnu --toolchain-dir ./cross-loongarch64-linux-gnu --only jemalloc --jemalloc-ver 5.3.1
EOF
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --target)        require_option_value "$@"; TARGET="$2"; shift 2;;
        --toolchain-dir) require_option_value "$@"; TOOLCHAIN_DIR="$2"; shift 2;;
        --work-dir)      require_option_value "$@"; WORK_DIR="$2"; shift 2;;
        --download-dir)  require_option_value "$@"; DOWNLOAD_DIR="$2"; shift 2;;
        --build-dir)     require_option_value "$@"; BUILD_DIR="$2"; shift 2;;
        --log-dir)       require_option_value "$@"; LOG_DIR="$2"; shift 2;;
        --skip)          require_option_value "$@"; validate_library_names "$1" "$2"; SKIP_LIBS="${SKIP_LIBS:+${SKIP_LIBS},}$2"; shift 2;;
        --only)          require_option_value "$@"; validate_library_names "$1" "$2"; ONLY_LIBS="${ONLY_LIBS:+${ONLY_LIBS},}$2"; shift 2;;
        --zlib-ver|--zlib-ng-ver|--lz4-ver|--zstd-ver|--snappy-ver|--jemalloc-ver)
            require_option_value "$@"
            [[ "$2" =~ ^[[:alnum:]][[:alnum:].+_-]*$ ]] || error "$1 的版本号无效: $2"
            version_var="${1#--}"
            version_var="${version_var//-/_}"
            printf -v "${version_var^^}" '%s' "$2"
            shift 2;;
        -j|--jobs)       require_option_value "$@"; require_positive_integer "$1" "$2"; JOBS="$2"; shift 2;;
        --clean)         CLEAN_BUILD=true; shift;;
        --list)          LIST_ONLY=true; shift;;
        -h|--help)       usage;;
        *)               error "未知选项: $1"; usage;;
    esac
done

if [[ "$LIST_ONLY" == true ]]; then
    printf '%-16s %-16s %s\n' '库名' '版本' '构建系统'
    for def in "${LIB_DEFS[@]}"; do
        parse_lib_def "$def"
        printf '%-16s %-16s %s\n' "$LIB_NAME" "$LIB_VER" "$LIB_BUILD"
    done
    exit 0
fi

require_positive_integer "构建线程数" "$JOBS"

if [[ -z "$TARGET" || -z "$TOOLCHAIN_DIR" ]]; then
    error "--target 和 --toolchain-dir 参数为必需。"
fi

# 空选择不能报告构建成功，在创建目录和获取源码前拒绝。
selected_count=0
for def in "${LIB_DEFS[@]}"; do
    if should_build "${def%%|*}"; then
        selected_count=$((selected_count + 1))
    fi
done
[[ "$selected_count" -gt 0 ]] || error "未选中任何依赖库，请检查 --only 和 --skip"

# ---------------------------------------------------------------------------
# 目录与工具链设置
# ---------------------------------------------------------------------------
TOOLCHAIN_DIR=$(realpath "$TOOLCHAIN_DIR")
canonicalize_dirs WORK_DIR
DOWNLOAD_DIR="${DOWNLOAD_DIR:-${WORK_DIR}/downloads}"
SRC_DIR="${WORK_DIR}/src-$TARGET"
BUILD_DIR="${BUILD_DIR:-${WORK_DIR}/build-libs-$TARGET}"
LOG_DIR="${LOG_DIR:-${WORK_DIR}/logs-libs-$TARGET}"
TARGET_SYSROOT="$TOOLCHAIN_DIR/$TARGET"

if [[ ! -d "$TARGET_SYSROOT" ]]; then
    error "未找到目标 sysroot 目录: $TARGET_SYSROOT \n请检查 --target 和 --toolchain-dir 参数是否正确匹配。"
fi

canonicalize_dirs DOWNLOAD_DIR SRC_DIR BUILD_DIR LOG_DIR

export PATH="$TOOLCHAIN_DIR/bin:$PATH"
export CC="${TARGET}-gcc"
export CXX="${TARGET}-g++"
export AR="${TARGET}-ar"
export AS="${TARGET}-as"
export LD="${TARGET}-ld"
export RANLIB="${TARGET}-ranlib"
export STRIP="${TARGET}-strip"
export NM="${TARGET}-nm"
export OBJCOPY="${TARGET}-objcopy"
export OBJDUMP="${TARGET}-objdump"

if ! command -v "$CC" &>/dev/null; then
    error "无法在 PATH 中找到交叉编译器 ${CC}，请检查 toolchain-dir 结构"
fi

info "工具链目录: $TOOLCHAIN_DIR"
info "目标 Sysroot: $TARGET_SYSROOT"
info "交叉编译器: $CC"

# ---------------------------------------------------------------------------
# 辅助函数
# ---------------------------------------------------------------------------

# 编译并安装单个库
build_package() {
    local lib_name="$1"
    local lib_ver="$2"
    local build_sys="$3"
    local extra_string="$4"

    # 将额外参数字符串转为数组 (支持引号包含空格的参数)
    local extra_args=()
    if [[ -n "$extra_string" ]]; then
        eval "extra_args=($extra_string)"
    fi

    step "=== 编译并安装 ${lib_name} ==="
    local build_pkg_dir="$BUILD_DIR/${lib_name}"
    assert_safe_to_delete "$build_pkg_dir"
    rm -rf "$build_pkg_dir" && mkdir -p "$build_pkg_dir"

    local src_pkg_dir="$SRC_DIR/${lib_name}-${lib_ver}"

    case "$build_sys" in
        autotools)
            cp -a "$src_pkg_dir/." "$build_pkg_dir/"
            (
                cd "$build_pkg_dir"
                if [[ "$lib_name" == zlib ]]; then
                    # zlib 的手写 configure 用 CHOST 选择目标系统，不接受 --host。
                    build_step "${lib_name}_configure" "$LOG_DIR" \
                        env CHOST="$TARGET" ./configure --prefix=/usr "${extra_args[@]}"
                else
                    build_step "${lib_name}_configure" "$LOG_DIR" \
                        ./configure --host="${TARGET}" --prefix=/usr "${extra_args[@]}"
                fi
                build_step "${lib_name}_build" "$LOG_DIR" \
                    make -j"${JOBS}"
                build_step "${lib_name}_install" "$LOG_DIR" \
                    make install DESTDIR="${TARGET_SYSROOT}"
            )
            ;;
        make)
            cp -a "$src_pkg_dir/." "$build_pkg_dir/"
            (
                cd "$build_pkg_dir"
                build_step "${lib_name}_build" "$LOG_DIR" \
                    make -j"${JOBS}" CC="$CC" CXX="$CXX" AR="$AR" PREFIX=/usr "${extra_args[@]}"
                build_step "${lib_name}_install" "$LOG_DIR" \
                    make install DESTDIR="${TARGET_SYSROOT}" \
                    CC="$CC" CXX="$CXX" AR="$AR" PREFIX=/usr "${extra_args[@]}"
            )
            ;;
        cmake)
            local target_cpu="${TARGET%%-*}"
            local cmake_args=(
                -DCMAKE_SYSTEM_NAME=Linux
                -DCMAKE_SYSTEM_PROCESSOR="$target_cpu"
                -DCMAKE_SYSROOT="$TARGET_SYSROOT"
                -DCMAKE_FIND_ROOT_PATH="$TARGET_SYSROOT"
                -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY
                -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY
                -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY
                -DCMAKE_C_COMPILER="$CC"
                -DCMAKE_CXX_COMPILER="$CXX"
                -DCMAKE_INSTALL_PREFIX=/usr
                -DCMAKE_POLICY_VERSION_MINIMUM=3.5
                "${extra_args[@]}"
            )

            # out-of-tree 构建，无需拷贝源码
            mkdir -p "$build_pkg_dir"
            (
                cd "$build_pkg_dir"
                build_step "${lib_name}_configure" "$LOG_DIR" \
                    cmake "$src_pkg_dir" "${cmake_args[@]}"
                build_step "${lib_name}_build" "$LOG_DIR" \
                    make -j"${JOBS}"
                build_step "${lib_name}_install" "$LOG_DIR" \
                    make install DESTDIR="${TARGET_SYSROOT}"
            )
            ;;
        *)
            error "未知的构建框架: $build_sys (库: $lib_name)"
            ;;
    esac

    ok "${lib_name} ${lib_ver} 编译安装完成"
}

# ---------------------------------------------------------------------------
# 阶段 1: 下载源码
# ---------------------------------------------------------------------------
step "=== 下载依赖库源码 ==="
for def in "${LIB_DEFS[@]}"; do
    parse_lib_def "$def"
    if should_build "$LIB_NAME"; then
        download "$LIB_URL" "$DOWNLOAD_DIR/${LIB_NAME}-${LIB_VER}.${LIB_EXT}"
    fi
done

# ---------------------------------------------------------------------------
# 阶段 2: 解压源码
# ---------------------------------------------------------------------------
step "=== 解压源码 ==="
for def in "${LIB_DEFS[@]}"; do
    parse_lib_def "$def"
    if should_build "$LIB_NAME" && [[ ! -d "$SRC_DIR/${LIB_NAME}-${LIB_VER}" ]]; then
        info "解压: ${LIB_NAME}-${LIB_VER}.${LIB_EXT}"
        extract_source_archive "$DOWNLOAD_DIR/${LIB_NAME}-${LIB_VER}.${LIB_EXT}" "$SRC_DIR/${LIB_NAME}-${LIB_VER}"
    fi
done

# ---------------------------------------------------------------------------
# 阶段 3: 编译并安装
# ---------------------------------------------------------------------------
for def in "${LIB_DEFS[@]}"; do
    parse_lib_def "$def"
    if should_build "$LIB_NAME"; then
        build_package "$LIB_NAME" "$LIB_VER" "$LIB_BUILD" "$LIB_EXTRA"
    else
        info "跳过编译 ${LIB_NAME}"
    fi
done

ok "请求的依赖库已经成功交叉编译并安装到 Sysroot 中！"
echo -e "你可以通过目录 ${GREEN}${TARGET_SYSROOT}/usr/lib${NC} 查看生成的库文件。"

# 构建后处理
clean_build_dir "$BUILD_DIR" "$LOG_DIR" "$CLEAN_BUILD"
