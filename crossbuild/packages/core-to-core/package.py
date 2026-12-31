import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="core-to-core", version="8e6c6bf09de5", description="核间缓存行往返延迟",
        git_url="https://github.com/ChipsandCheese/Microbenchmarks.git",
        git_ref="8e6c6bf09de5415bbaf8fa941375e05e5718e249",
        supports_shared=False,
        build_system="custom", custom_builder="build_core_to_core", pkg_type="executable",
        install_files={"core-to-core": "/usr/bin/core-to-core"},
    )


def build(engine, pkg, src, work, dest, result):
    def run(*cmd):
        engine.run(list(cmd), cwd=work, env=engine.env).check_returncode()

    run(engine.env["CC"], "-O2", "-static", "-std=gnu11",
        src / "CoherencyLatency/PThreadsCoherencyLatency.c", "-pthread", "-o", pkg.name)
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
