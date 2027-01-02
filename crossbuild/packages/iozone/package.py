"""IOzone 文件系统测试。"""
import recipes


def recipe(PackageDef):
    return PackageDef(
        name="iozone", version="3.511", description="IOzone 文件系统读写测试",
        source_url="https://www.iozone.org/src/current/iozone3_511.tgz", version_locked=True,
        build_system="custom", custom_builder="build_iozone", pkg_type="executable",
        linux_only=True, supports_shared=False, install_files={"iozone": "/usr/bin/iozone"},
    )


def build(engine, pkg, src, work, dest, result):
    # 沿用上游 linux-generic 的三个源文件和宏，避免并行 make 用隐式规则重复编译 libasync.o。
    base = src / "src/current"
    recipes.program(engine, pkg, work, dest, [
        "-O3", "-static", "-std=gnu17", "-Dunix", "-Dlinux", "-DHAVE_ANSIC_C",
        "-DASYNC_IO", "-DHAVE_PREAD", "-DSHARED_MEM", "-D_LARGEFILE64_SOURCE",
        '-DNAME="linux-generic"', base / "iozone.c", base / "libasync.c", base / "libbif.c",
        "-pthread", "-lrt",
    ])
