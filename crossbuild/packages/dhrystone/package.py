import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="dhrystone", version="2.1", description="UnixBench Dhrystone 2",
        git_url="https://github.com/kdlucas/byte-unixbench.git",
        git_ref="357c27188a54d3963bc4372dc7bf5c545e89e0fd",
        supports_shared=False,
        build_system="custom", custom_builder="build_dhrystone", pkg_type="executable",
        install_files={"dhrystone": "/usr/bin/dhrystone"},
    )


def build(engine, pkg, src, work, dest, result):
    def run(*cmd):
        engine.run(list(cmd), cwd=work, env=engine.env).check_returncode()

    base = src / "UnixBench/src"
    run(engine.env["CC"], "-O2", "-static", "-std=gnu89", "-DTIME", "-DHZ=100",
        base / "dhry_1.c", base / "dhry_2.c", "-o", pkg.name)
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
