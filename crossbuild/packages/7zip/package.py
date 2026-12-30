def recipe(PackageDef):
    folder = "CPP/7zip/Bundles/Alone2"
    return PackageDef(
        name="7zip",
        version="26.07",
        description="7-Zip 独立命令行工具和内置基准测试",
        archive_ext="tar.gz",
        build_system="make",
        pkg_type="executable",
        program="7zz",
        # 使用上游通用 C/C++ 构建，避免按宿主架构启用汇编。由 --strip 控制精简。
        make_args=["-C", folder, "-f", "makefile.gcc", "O=_o", "LFLAGS_STRIP=",
                   "CFLAGS_WARN_WALL=-Wall -Wextra"],
        has_install_target=False,
        install_files={f"{folder}/_o/7zz": "/usr/bin/7zz"},
    )
