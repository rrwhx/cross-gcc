def recipe(PackageDef):
    return PackageDef(
        name="stress-ng",
        version="0.22.02",
        description="系统压力测试",
        archive_ext="tar.gz",
        pkg_type="executable",
        build_system="make",
        link_args_auto=False,
        static_args=["STATIC=1"],
        make_args=["stress-ng"],
        has_install_target=False,
        install_files={"stress-ng": "/usr/bin/stress-ng"},
        supports_shared=False, note="可用压力项取决于目标系统头文件和库",
        release_default=True,
    )
