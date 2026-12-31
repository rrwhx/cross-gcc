import re


def archive_stem(version):
    # SQLite 的发布编号在主版本后为其余三段各保留两位。
    match = re.fullmatch(r"3\.([0-9]{1,2})\.([0-9]{1,2})(?:\.([0-9]{1,2}))?", version)
    if not match:
        raise ValueError(f"sqlite3: 需要 3.x.y 或 3.x.y.z 格式的版本: {version}")
    return "sqlite-autoconf-3" + "".join(part.zfill(2) for part in match.groups("0"))


def recipe(PackageDef):
    version = "3.55.0"
    return PackageDef(
        products=("sqlite3", "libsqlite3", "sqlite3.h"),
        name="sqlite3",
        version=version,
        description="SQLite 数据库 (库 + CLI)",
        archive_ext="tar.gz",
        archive_stem=archive_stem(version),
        build_system="autotools",
        pkg_type="executable",
        # 静态 CLI 由 SQLite 自身控制，不依赖目标环境的行编辑库和动态扩展。
        static_args=["--static-cli-shell", "--disable-readline", "--disable-load-extension"],
        static_link_exe=False,
        release_default=True,
    )
