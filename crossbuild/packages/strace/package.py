def recipe(PackageDef):
    return PackageDef(
        products=("strace",),
        name="strace",
        version="7.4",
        description="系统调用跟踪",
        archive_ext="tar.xz",
        pkg_type="executable",
        build_system="autotools",
        # 只解码目标本身的 ABI，避免交叉编译时检测其他位宽的运行库。
        configure_args=["--enable-mpers=no", "--without-libunwind", "--without-libdw", "--without-libselinux"],
        link_args_auto=False,
        static_env={"LDFLAGS": "-static -pthread"},
        supports_shared=False,
        release_default=True,
    )
