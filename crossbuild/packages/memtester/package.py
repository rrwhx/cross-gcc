import recipes


def recipe(PackageDef):
    return PackageDef(
        name="memtester",
        version="4.7.1",
        description="内存读写校验",
        archive_ext="tar.gz",
        pkg_type="executable",
        build_system="custom",
        custom_builder="build_memtester",
        install_files={"memtester": "/usr/bin/memtester"},
        supports_shared=False,
        release_default=True,
    )


def build(engine, pkg, src, work, dest, result):
    recipes.program(engine, pkg, work, dest, [
        "-O2", "-DPOSIX", "-D_POSIX_C_SOURCE=200809L", "-D_FILE_OFFSET_BITS=64",
        "-DTEST_NARROW_WRITES", "-static", src / "memtester.c", src / "tests.c",
    ])
