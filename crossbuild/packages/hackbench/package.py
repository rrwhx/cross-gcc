"""只编译 rt-tests 中不依赖 libnuma 的 hackbench。"""
import recipes


def recipe(PackageDef):
    return PackageDef(
        name="hackbench", version="2.11", description="Linux 调度器和管道、套接字通信测试",
        source_url="https://cdn.kernel.org/pub/linux/utils/rt-tests/rt-tests-{ver}.tar.xz",
        single_file="src/hackbench/hackbench.c", linux_only=True, supports_shared=False,
        build_system="custom", custom_builder="build_hackbench", pkg_type="executable",
        install_files={"hackbench": "/usr/bin/hackbench"},
    )


def build(engine, pkg, src, work, dest, result):
    recipes.program(engine, pkg, work, dest, ["-O2", "-static", "-pthread", "-D_GNU_SOURCE",
                                              "-DVERSION=" + pkg.version, src / pkg.single_file])
