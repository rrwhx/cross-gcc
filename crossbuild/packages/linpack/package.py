import recipes


def recipe(PackageDef):
    return PackageDef(
        name="linpack", version="0cd0fab81e16", description="经典双精度 LINPACK",
        git_url="https://github.com/ereyes01/linpack.git",
        git_ref="0cd0fab81e16beee0b4fea677b52467b6de86d43",
        supports_shared=False, single_file="linpack.c",
        build_system="custom", custom_builder="build_linpack", pkg_type="executable",
        install_files={"linpack": "/usr/bin/linpack"},
    )


def build(engine, pkg, src, work, dest, result):
    recipes.program(engine, pkg, work, dest, ["-O2", "-static", "-std=c11", src / "linpack.c", "-lm"])
