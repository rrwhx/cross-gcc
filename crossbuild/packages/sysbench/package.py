def recipe(PackageDef):
    # 经典 C 版保留 memory、threads，不引入 LuaJIT 或数据库客户端。
    return PackageDef(
        name="sysbench", version="0.4.12", description="经典版内存、线程和互斥锁测试",
        git_url="https://github.com/akopytov/sysbench.git",
        git_ref="ecb0ace49de3e724c3f13d46db1760f7c5fad1ae",
        build_system="autotools", autoreconf=True, pkg_type="executable",
        configure_args=["--without-mysql", "--without-pgsql"],
        static_env={"CFLAGS": "-O2 -std=gnu99 -fcommon"},
        make_args=["LDFLAGS=-all-static"], supports_shared=False,
        note="按经典 0.4 系列配置，其他系列的构建参数可能不同",
        has_install_target=False, install_files={"sysbench/sysbench": "/usr/bin/sysbench"},
    )
