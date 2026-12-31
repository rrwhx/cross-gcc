def recipe(PackageDef):
    return PackageDef(
        products=("circustent",),
        name="circustent", version="834246bc1f26", description="CircusTent 原子操作测试（POSIX 线程）",
        git_url="https://github.com/tactcomplabs/circustent.git",
        git_ref="834246bc1f260cd8d72a6004aa499d78a9feba5c",
        supports_shared=False,
        build_system="cmake", pkg_type="executable",
        cmake_args=["-DENABLE_PTHREADS=ON", "-DCT_LINKER_FLAGS=-pthread"],
    )
