def recipe(PackageDef):
    return PackageDef(
        name="mbw",
        version="2.0",
        description="内存带宽测试",
        archive_ext="tar.gz",
        build_system="make",
        pkg_type="executable",
        make_args=["mbw", "CFLAGS=-O2"],
        has_install_target=False,
        install_files={"mbw": "/usr/bin/mbw"},
        release_default=True,
    )
