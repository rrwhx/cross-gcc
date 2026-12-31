import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="simdjson", version="7ed5fb439a30", description="JSON 文件解析测试（simdjson）",
        git_url="https://github.com/simdjson/simdjson.git",
        git_ref="7ed5fb439a3063ffeb4678fffde2439c19d32944",
        supports_shared=False,
        build_system="custom", custom_builder="build_simdjson", pkg_type="executable",
        install_files={"simdjson": "/usr/bin/simdjson"},
    )


def build(engine, pkg, src, work, dest, result):
    def run(*cmd):
        engine.run(list(cmd), cwd=work, env=engine.env).check_returncode()

    from pathlib import Path
    driver = Path(__file__).resolve().parents[1] / "jsonbench.cpp"
    run(engine.env["CXX"], "-O3", "-static", "-std=c++17", "-pthread", driver,
        "-I", src / "singleheader", src / "singleheader/simdjson.cpp", "-o", pkg.name)
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
