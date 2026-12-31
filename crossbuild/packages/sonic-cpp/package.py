import recipes


def recipe(PackageDef):
    return PackageDef(
        name="sonic-cpp", version="dac4b9631f98", description="JSON 文件解析测试（sonic-cpp）",
        git_url="https://github.com/bytedance/sonic-cpp.git",
        git_ref="dac4b9631f981215cd328f31f4bd63c0a8948bfb",
        supports_shared=False, note="x86_64 需要 SSE4.2 和 PCLMUL",
        build_system="custom", custom_builder="build_sonic_cpp", pkg_type="executable",
        install_files={"sonic-cpp": "/usr/bin/sonic-cpp"},
    )


def build(engine, pkg, src, work, dest, result):
    flags = ["-msse4.2", "-mpclmul"] if engine.args.cpu == "x86_64" else []
    recipes.json_benchmark(engine, pkg, work, dest, [*flags, "-DSONIC", "-I", src / "include"])
