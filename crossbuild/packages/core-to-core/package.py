import recipes


def recipe(PackageDef):
    return PackageDef(
        name="core-to-core", version="8e6c6bf09de5", description="核间缓存行往返延迟",
        git_url="https://github.com/ChipsandCheese/Microbenchmarks.git",
        git_ref="8e6c6bf09de5415bbaf8fa941375e05e5718e249",
        supports_shared=False, single_file="CoherencyLatency/PThreadsCoherencyLatency.c",
        build_system="custom", custom_builder="build_core_to_core", pkg_type="executable",
        install_files={"core-to-core": "/usr/bin/core-to-core"},
    )


def build(engine, pkg, src, work, dest, result):
    recipes.program(engine, pkg, work, dest, [
        "-O2", "-static", "-std=gnu11", src / "CoherencyLatency/PThreadsCoherencyLatency.c", "-pthread",
    ])
