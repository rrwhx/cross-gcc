def recipe(PackageDef):
    return PackageDef(
        name="bzip2",
        version="1.0.8",
        description="bzip2 压缩工具和 libbz2 静态库",
        archive_ext="tar.gz",
        build_system="make",
        pkg_type="executable",
        supports_shared=False,
        # 默认目标会执行刚编出的程序，安装目标也不支持 DESTDIR。
        make_args=["bzip2", "bzip2recover"],
        has_install_target=False,
        install_files={
            "bzip2": "/usr/bin/bzip2",
            "bzip2recover": "/usr/bin/bzip2recover",
            "libbz2.a": "/usr/lib/libbz2.a",
            "bzlib.h": "/usr/include/bzlib.h",
        },
        release_default=True,
    )


def configure(pkg, args):
    if not args.native:
        pkg.make_args.append(f"RANLIB={args.target}-ranlib")
