def recipe(PackageDef):
    return PackageDef(
        name="jemalloc",
        version="5.3.1",
        description="高性能内存分配器",
        archive_ext="tar.bz2",
        build_system="autotools",
        configure_args=["EXTRA_CXXFLAGS=-include stdexcept"],
        pkg_type="library",
    )
