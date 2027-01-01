"""固定目标内核和单线程，避免根据构建机 CPU 选择指令集。"""
import artifacts
from packages.openblas.package import recipe as library


TARGETS = {"x86_64": "CORE2", "aarch64": "ARMV8", "riscv64": "RISCV64_GENERIC"}


def recipe(PackageDef):
    return PackageDef(
        name="openblas-bench", version="0.3.34", description="OpenBLAS 单线程矩阵乘与向量加法",
        source_url="https://github.com/OpenMathLib/OpenBLAS/releases/download/v{ver}/OpenBLAS-{ver}.tar.gz",
        arches=tuple(TARGETS), linux_only=True, supports_shared=False,
        pkg_type="executable", build_system="custom", custom_builder="build_openblas_bench",
        copy_source=True, install_files=library(PackageDef).install_files,
    )


def build(engine, pkg, src, work, dest, result):
    cpu = TARGETS[engine.args.cpu]
    result.inputs["openblas_target"] = cpu
    make = ["make", f"-j{engine.jobs}", f"TARGET={cpu}", "HOSTCC=gcc", "NOFORTRAN=1",
            "NO_LAPACK=1", "NO_SHARED=1", "USE_THREAD=0", "CROSS=1",
            *[f"{k}={engine.env[k]}" for k in ("CC", "AR", "RANLIB") if k in engine.env]]
    for step, flags in [("libs", ["libs"]),
                        ("bench", ["-C", "benchmark", "CFLAGS=-O3 -static",
                                   "dgemm.goto", "sgemm.goto", "daxpy.goto"])]:
        engine.run(make + flags, cwd=src, env=engine.env,
                   log_file=engine.log_dir / f"{pkg.name}_{step}.log").check_returncode()
    if engine.install:
        artifacts.install_declared(engine, pkg, src, dest)
