def recipe(PackageDef):
    return PackageDef(
        products=("libopenblas", "cblas.h"),
        name="openblas",
        version="develop",
        description="OpenBLAS 线性代数库 (含 benchmark)",
        git_url="https://github.com/OpenMathLib/OpenBLAS.git",
        build_system="make",
        pkg_type="library",
        # make 没有统一的"只建静态库"变量名: lz4 用 BUILD_SHARED=no,
        # OpenBLAS 用 NO_SHARED=1。不关掉则它仍会去链 .so, 而 LDFLAGS=-static
        # 会使共享库链接报 crtbeginT.o 重定位错误 (实测确认)
        link_args_auto=False,
        static_args=["NO_SHARED=1"],
        # 主库构建不需 -static; benchmark 的静态链接由下面的 CFLAGS 负责
        static_link_exe=False,
        # 只编译随包安装的三项，库名与架构参数由上游 Makefile.conf 提供。
        post_build_steps=[{"dir": "benchmark", "target": "dgemm.goto",
                           "args": ["sgemm.goto", "daxpy.goto"]}],
        install_files={
            "benchmark/dgemm.goto": "/usr/bin/openblas-bench-dgemm",
            "benchmark/sgemm.goto": "/usr/bin/openblas-bench-sgemm",
            "benchmark/daxpy.goto": "/usr/bin/openblas-bench-daxpy",
        },
    )


def configure(pkg, args):
    if args.static:
        pkg.post_build_steps[0]["args"].append("CFLAGS=-static")
