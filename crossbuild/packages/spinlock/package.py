import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="spinlock", version="b8b18f473e67", description="多线程自旋锁测试",
        git_url="https://github.com/geidav/spinlocks-bench.git",
        git_ref="b8b18f473e67d8650d9f0675384a006a0b448ffe",
        supports_shared=False,
        build_system="custom", custom_builder="build_spinlock", pkg_type="executable",
        install_files={"spinlock": "/usr/bin/spinlock"},
    )


def build(engine, pkg, src, work, dest, result):
    def run(*cmd):
        engine.run(list(cmd), cwd=work, env=engine.env).check_returncode()

    run("cp", src / "main.cpp", src / "os.hpp", src / "excllocks.hpp", src / "rwlocks.hpp", ".")
    run("sed", "-i", "s/^#define OS  *WIN$/#define OS UNIX/", "os.hpp")
    run(engine.env["CXX"], "-std=c++17", "-O2", "-static", "main.cpp", "-pthread", "-o", pkg.name)
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
