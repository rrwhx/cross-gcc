import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="whetstone", version="357c27188a54", description="UnixBench 双精度 Whetstone",
        git_url="https://github.com/kdlucas/byte-unixbench.git",
        git_ref="357c27188a54d3963bc4372dc7bf5c545e89e0fd",
        supports_shared=False,
        build_system="custom", custom_builder="build_whetstone", pkg_type="executable",
        install_files={"whetstone": "/usr/bin/whetstone"},
    )


def build(engine, pkg, src, work, dest, result):
    def run(*cmd):
        engine.run(list(cmd), cwd=work, env=engine.env).check_returncode()

    run(engine.env["CC"], "-O2", "-static", "-std=gnu89", "-DTIME", "-DDP", "-DGTODay",
        "-DUNIXBENCH", src / "UnixBench/src/whets.c", "-lm", "-o", pkg.name)
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
