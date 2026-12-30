def recipe(PackageDef):
    return PackageDef(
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
        # 主库建好后再进 benchmark/ 编 goto 目标。
        # 注: goto 是 make 目标名, 不是文件名 —— 它会产出 172 个 *.goto 基准程序
        # 不硬编码 LIBNAME: 它含检测到的 CPU 微架构与版本号
        # (如 libopenblas_nehalemp-r0.3.19.dev.a), 写死会在其他架构/版本下失效;
        # benchmark/Makefile 会从 ../Makefile.conf 读到正确的 LIBNAME。
        # 同理不带 -m32 (那是 32 位 x86 专用, 与交叉目标无关)
        post_build_steps=[{"dir": "benchmark", "target": "goto",
                           "args": ["CFLAGS=-static"]}],
        # make install 只装库与头文件, benchmark 不在其中;
        # 挑几个典型的进安装树 (全收 172 个会把发布包撑得太大)
        install_files={
            "benchmark/dgemm.goto": "/usr/bin/openblas-bench-dgemm",
            "benchmark/sgemm.goto": "/usr/bin/openblas-bench-sgemm",
            "benchmark/daxpy.goto": "/usr/bin/openblas-bench-daxpy",
        },
    )
