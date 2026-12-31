def recipe(PackageDef):
    return PackageDef(
        products=("libz-ng", "zlib-ng.h"),
        name="zlib-ng",
        version="2.3.3",
        description="zlib 高性能替代 (SIMD 优化)",
        archive_ext="tar.gz",
        build_system="cmake",
        cmake_args=["-DZLIB_COMPAT=OFF", "-DZLIB_ENABLE_TESTS=OFF"],
        pkg_type="library",
        release_default=True,
    )
