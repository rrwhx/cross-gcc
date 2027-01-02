"""使用 SQLite 完整源码中的 speedtest1 目标，自带 SQL 工作负载。"""


def recipe(PackageDef):
    return PackageDef(
        name="sqlite-bench", version="3.55.0", description="SQLite 上游 speedtest1 数据库测试",
        # 完整源码按发布年份和 SQLite 数字编号归档，autoconf 精简包不含测试。
        source_url="https://www.sqlite.org/2026/sqlite-src-3550000.zip", version_locked=True,
        build_system="autotools", pkg_type="executable", supports_shared=False,
        configure_args=["--disable-tcl", "--disable-load-extension", "--disable-readline"],
        make_args=["speedtest1"], has_install_target=False,
        install_files={"speedtest1": "/usr/bin/sqlite-bench"},
    )
