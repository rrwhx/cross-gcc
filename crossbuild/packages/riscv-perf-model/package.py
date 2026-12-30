def recipe(PackageDef):
    return PackageDef(
        name="riscv-perf-model",
        version="master",
        description="RISC-V 性能模型 (基于 Sparta)",
        git_url="https://github.com/riscv-software-src/riscv-perf-model.git",
        git_recursive=True,
        build_system="cmake",
        cmake_args=["-DCMAKE_BUILD_TYPE=Release"],
        dependencies=["sparta"],
        pkg_type="framework",
    )
