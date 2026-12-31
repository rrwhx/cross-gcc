def recipe(PackageDef):
    return PackageDef(
        products=("libsnappy", "snappy.h"),
        name="snappy",
        version="1.2.2",
        description="Google 快速压缩",
        archive_ext="tar.gz",
        build_system="cmake",
        cmake_args=["-DSNAPPY_BUILD_TESTS=OFF", "-DSNAPPY_BUILD_BENCHMARKS=OFF"],
        pkg_type="library",
        release_default=True,
    )
