def recipe(PackageDef):
    return PackageDef(
        products=("x265", "libx265"),
        name="x265",
        version="master",
        description="H.265/HEVC 编码器",
        git_url="https://bitbucket.org/multicoreware/x265_git.git",
        git_ref="b81f650e21e8aacbe6a9ad04ce14aefc05b932c0",
        build_system="cmake",
        source_subdir="source",
        static_args=["-DENABLE_SHARED=OFF", "-DSTATIC_LINK_CRT=ON"],
        supports_shared=True,
        supports_static_libs=True,
        pkg_type="executable", program="x265",
    )


def configure(pkg, args):
    # 上游默认单独用 rv64gcv 编译部分文件。显式指定基础 ISA 时禁止混入 V。
    if args.march and args.cpu == "riscv64":
        pkg.cmake_args.append("-DENABLE_RVV=" + ("ON" if args.riscv_vector else "OFF"))
