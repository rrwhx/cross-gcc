def recipe(PackageDef):
    return PackageDef(
        products=("lz4", "liblz4"),
        name="lz4",
        version="1.10.0",
        description="极快无损压缩 (库 + CLI)",
        archive_ext="tar.gz",
        build_system="make",
        pkg_type="library",
        # 同时产出 liblz4.a 与 lz4 CLI, CLI 必须静态否则进不了 initramfs
        static_link_exe=True,
        release_default=True,
    )


def configure(pkg, args):
    # 编译和安装都要按目标系统选择库后缀及链接选项。
    if not args.native and "-linux-" in args.target:
        flags = pkg.static_args if args.static else pkg.shared_args
        flags.append("TARGET_OS=Linux")
