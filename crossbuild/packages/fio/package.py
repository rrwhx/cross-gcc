def recipe(PackageDef):
    return PackageDef(
        products=("fio",),
        name="fio",
        version="3.43",
        git_ref="d2dcd7e053d1902d2420f151c83990e6acdd9f8c",
        description="灵活的 I/O 压测工具",
        git_url="https://github.com/axboe/fio.git",
        build_system="autotools",
        pkg_type="executable",
        # fio 手写 configure: 不认 --host, 交叉靠 --cc=<triple>-gcc;
        # 静态链接靠它自己的 --build-static, 无需再注入 -static LDFLAGS
        host_arg="",
        cc_arg="--cc={cc}",
        link_args_auto=False,
        static_args=["--build-static"],
        static_link_exe=False,
        supports_shared=False,
        # x86 交叉 GCC 也接受 -march=native，发行包应使用目标工具链的默认指令集。
        configure_args=["--disable-native", "--disable-tcmalloc", "--disable-rdma"],
        release_default=True,
    )
