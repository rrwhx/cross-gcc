import recipes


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
    single = src / "singleheader"
    recipes.json_benchmark(engine, pkg, work, dest, ["-I", single, single / "simdjson.cpp"])
