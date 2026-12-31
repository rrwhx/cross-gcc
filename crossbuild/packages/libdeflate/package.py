def recipe(PackageDef):
    return PackageDef(
        products=("libdeflate-gzip", "libdeflate-gunzip", "libdeflate"),
        name="libdeflate",
        version="1.27",
        description="DEFLATE 压缩库及 libdeflate-gzip",
        archive_ext="tar.gz",
        build_system="cmake",
        pkg_type="library",
        program="libdeflate-gzip",
        static_link_exe=True,
        static_args=["-DLIBDEFLATE_BUILD_SHARED_LIB=OFF"],
        shared_args=["-DLIBDEFLATE_BUILD_STATIC_LIB=OFF"],
        release_default=True,
    )
