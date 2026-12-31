import recipes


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
    files = ["main.cpp", "os.hpp", "excllocks.hpp", "rwlocks.hpp"]
    engine.run(["cp", *(src / name for name in files), "."], cwd=work, env=engine.env).check_returncode()
    engine.run(["sed", "-i", "s/^#define OS  *WIN$/#define OS UNIX/", "os.hpp"],
               cwd=work, env=engine.env).check_returncode()
    if "#define OS UNIX" not in (work / "os.hpp").read_text():
        raise ValueError("spinlock 的 OS 宏未切换到 UNIX，请检查上游头文件")
    recipes.program(engine, pkg, work, dest, ["-std=c++17", "-O2", "-static", "main.cpp", "-pthread"],
                    cxx=True)
