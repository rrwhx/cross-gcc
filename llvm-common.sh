#!/usr/bin/env bash
# 原生和交叉 LLVM 共用源码获取与宿主 CMake 参数。目标运行库由各入口配置。

prepare_llvm_source() {
    local -n src=$1
    local ver=$2 downloads=$3 archive
    if [[ -n $src ]]; then
        [[ -d $src ]] || error "源码目录不存在: $src"
        src=$(realpath "$src")
    elif [[ $ver == git* ]]; then
        src="$downloads/llvm-project"
        parse_git_ver "$ver"
        git_clone "https://${MIRROR:-$DEFAULT_MIRROR}/git/llvm-project.git" "$src" 1 "$_GIT_REF"
    else
        archive="llvm-project-$ver.src.tar.xz"
        src="$downloads/llvm-project-$ver.src"
        download_mirrored llvm "$archive" "$downloads/$archive"
        if [[ ! -d $src ]]; then
            step "解压 LLVM 源码: $archive"
            extract_source_archive "$downloads/$archive" "$src"
        fi
    fi
}

llvm_host_options() {
    local -n opts=$1
    local static=$2 link_jobs=$3 zlib=FORCE_ON host_libz_a
    if [[ -n $link_jobs ]]; then
        opts+=("-DLLVM_PARALLEL_LINK_JOBS=$link_jobs")
    fi
    if [[ $static != true ]]; then
        opts+=(-DLLVM_ENABLE_ZLIB=FORCE_ON)
        return
    fi

    opts+=(
        "-DCMAKE_EXE_LINKER_FLAGS=-static"
        # PIC=OFF 才能跳过 libclang-cpp.so / libLLVM.so 等共享库
        # (否则会把非 PIC 的 libz.a 链进共享库而失败)
        -DLLVM_ENABLE_PIC=OFF
        # 静态可执行文件没有 dynamic section，安装阶段的 RPATH 改写会失败
        -DCMAKE_SKIP_RPATH=ON
        -DLLVM_STATIC_LINK_CXX_STDLIB=ON
        -DLLVM_BUILD_LLVM_DYLIB=OFF
        -DLLVM_LINK_LLVM_DYLIB=OFF
        -DLLVM_BUILD_LLVM_C_DYLIB=OFF
        -DCLANG_LINK_CLANG_DYLIB=OFF
        -DLLVM_ENABLE_PLUGINS=OFF
        -DCLANG_PLUGIN_SUPPORT=OFF
        -DLLVM_ENABLE_LIBEDIT=OFF
        -DLLVM_ENABLE_LIBXML2=OFF
        -DLLVM_ENABLE_ZSTD=OFF
    )

    if ! host_has_static_lib libc.a; then
        warn "未找到 libc.a，静态链接可能失败。请安装 glibc-static (RPM) 或 libc6-dev (DEB)。"
    fi
    if ! host_has_static_lib libstdc++.a; then
        warn "未找到 libstdc++.a，静态链接可能失败。请安装 libstdc++-static (RPM) 或 libstdc++-dev (DEB)。"
    fi
    host_libz_a="$(gcc -print-file-name=libz.a 2>/dev/null || true)"
    if [[ -f "$host_libz_a" ]]; then
        # FindZLIB 默认优先找到 libz.so，-static 下显式链接 .so 会报
        # "attempted static link of dynamic object"，因此直接指定静态库。
        host_libz_a="$(realpath "$host_libz_a")"
        opts+=(
            "-DZLIB_LIBRARY_RELEASE=${host_libz_a}"
            "-DZLIB_LIBRARY=${host_libz_a}"
        )
    else
        zlib=OFF
        warn "未找到 libz.a，静态构建已关闭 zlib 支持 (装 zlib-static / zlib1g-dev 可启用)。"
    fi
    opts+=("-DLLVM_ENABLE_ZLIB=$zlib")
}
