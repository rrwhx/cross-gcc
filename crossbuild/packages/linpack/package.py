import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="linpack", version="0cd0fab81e16", description="经典双精度 LINPACK",
        git_url="https://github.com/ereyes01/linpack.git",
        git_ref="0cd0fab81e16beee0b4fea677b52467b6de86d43",
        supports_shared=False,
        build_system="custom", custom_builder="build_linpack", pkg_type="executable",
        install_files={"linpack": "/usr/bin/linpack"},
    )


def build(engine, pkg, src, work, dest, result):
    def run(*cmd):
        engine.run(list(cmd), cwd=work, env=engine.env).check_returncode()

    run(engine.env["CC"], "-O2", "-static", "-std=c11", src / "linpack.c", "-lm", "-o", pkg.name)
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
