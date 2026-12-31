def recipe(PackageDef):
    return PackageDef(
        products=("zstd", "libzstd"),
        name="zstd",
        version="1.5.7",
        description="Zstandard 压缩 (库 + CLI)",
        archive_ext="tar.gz",
        # 上游 Makefile 不识别 BUILD_SHARED=no；CMake 提供明确的共享库开关。
        build_system="cmake",
        source_subdir="build/cmake",
        cmake_args=["-DZSTD_BUILD_TESTS=OFF"],
        static_args=["-DZSTD_BUILD_SHARED=OFF"],
        pkg_type="library",
        # 同时产出 libzstd.a 与 zstd CLI
        static_link_exe=True,
        release_default=True,
    )
