def recipe(PackageDef):
    return PackageDef(
        products=("xz", "liblzma"),
        name="xz",
        version="5.8.5",
        description="XZ Utils 压缩工具和 liblzma",
        archive_ext="tar.xz",
        build_system="cmake",
        pkg_type="executable",
        cmake_args=["-DCMAKE_BUILD_TYPE=Release", "-DXZ_NLS=OFF", "-DXZ_DOC=OFF",
                    "-DXZ_TOOL_SCRIPTS=OFF", "-DXZ_TOOL_XZDEC=OFF",
                    "-DXZ_TOOL_LZMADEC=OFF", "-DXZ_TOOL_LZMAINFO=OFF"],
        release_default=True,
    )
