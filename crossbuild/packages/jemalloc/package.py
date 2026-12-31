def recipe(PackageDef):
    return PackageDef(
        products=("libjemalloc", "jemalloc.h"),
        name="jemalloc",
        version="5.3.1",
        description="高性能内存分配器",
        archive_ext="tar.bz2",
        build_system="autotools",
        configure_args=["EXTRA_CXXFLAGS=-include stdexcept"],
        note="交叉编译时请按目标系统确认页大小",
        pkg_type="library",
    )
