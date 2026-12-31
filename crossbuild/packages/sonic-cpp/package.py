import os
import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="sonic-cpp", version="dac4b9631f98", description="JSON 文件解析测试（sonic-cpp）",
        git_url="https://github.com/bytedance/sonic-cpp.git",
        git_ref="dac4b9631f981215cd328f31f4bd63c0a8948bfb",
        supports_shared=False,
        build_system="custom", custom_builder="build_sonic_cpp", pkg_type="executable",
        install_files={"sonic-cpp": "/usr/bin/sonic-cpp"},
    )


def build(engine, pkg, src, work, dest, result):
    def run(*cmd):
        engine.run(list(cmd), cwd=work, env=engine.env).check_returncode()

    from pathlib import Path
    driver = Path(__file__).resolve().parents[1] / "jsonbench.cpp"
    cpu = engine.target.split("-")[0] or os.uname().machine
    flags = ["-msse4.2", "-mpclmul"] if cpu == "x86_64" else []
    run(engine.env["CXX"], "-O3", "-static", "-std=c++17", "-pthread", driver,
        *flags, "-DSONIC", "-I", src / "include", "-o", pkg.name)
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
