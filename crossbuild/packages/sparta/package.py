def recipe(PackageDef):
    return PackageDef(
        name="sparta",
        version="map_v2",
        description="MAP/Sparta 建模框架",
        git_url="https://github.com/sparcians/map.git",
        git_ref="map_v2",
        git_recursive=True,
        build_system="cmake",
        source_subdir="sparta",
        cmake_args=["-DCMAKE_BUILD_TYPE=Release"],
        pkg_type="framework",
        dependencies=[],  # system deps: libhdf5-dev libsqlite3-dev ...
    )
