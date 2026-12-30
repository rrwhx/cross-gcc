def recipe(PackageDef):
    return PackageDef(
        name="sqlite3",
        version="3.55.0",
        description="SQLite 数据库 (库 + CLI)",
        archive_ext="tar.gz",
        archive_stem="sqlite-autoconf-3550000",
        build_system="autotools",
        pkg_type="executable",
        # 静态 CLI 由 SQLite 自身控制，不依赖目标环境的行编辑库和动态扩展。
        static_args=["--static-cli-shell", "--disable-readline", "--disable-load-extension"],
        static_link_exe=False,
        release_default=True,
    )
