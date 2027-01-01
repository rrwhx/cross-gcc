"""使用 GNU libc 自带的输入生成和计时程序，随程序静态链接本次构建的 libc。"""
from pathlib import Path
import subprocess

import artifacts

TESTS = ("memcpy", "memcpy-random", "memmove", "memset", "memcmp", "strlen", "strcmp", "strchr")


def recipe(PackageDef):
    return PackageDef(
        name="glibc-bench", version="2.44", description="GNU libc 字符串和内存函数基准",
        source_url="https://ftp.gnu.org/gnu/glibc/glibc-{ver}.tar.xz",
        pkg_type="executable", supports_shared=False, linux_only=True, glibc_only=True,
        build_system="custom", custom_builder="build_glibc_bench",
        install_files={f"benchtests/bench-{f}": f"/usr/bin/bench-{f}" for f in TESTS},
    )


def build(engine, pkg, src, work, dest, result):
    args = [src / "configure", "--prefix=/usr", "--disable-werror", "--disable-nscd"]
    if not engine.native:
        host = subprocess.check_output(["gcc", "-dumpmachine"], text=True).strip()
        headers = (Path(engine.sysroot) / "usr/include" if engine.sysroot
                   else Path("/usr") / engine.target / "include")
        if not (headers / "linux/version.h").is_file():
            raise ValueError(f"缺少目标 Linux 头文件: {headers}")
        args += [f"--build={host}", f"--host={engine.target}", f"--with-headers={headers}"]
    # 仅需 C 测试，使用 glibc 自带的 links-dso-program-c，避免依赖外部 libstdc++。
    make = ["make", f"-j{engine.jobs}", "CXX="]
    # bench-build 要引用刚构建的 libc.a、libsupport.a 等产物。
    for step, cmd in [
        ("configure", args), ("libc", make),
        ("bench", [*make, "bench-build", "STATIC-BENCHTESTS=yes", "BENCHSET=string-benchset",
                   "string-benchset=" + " ".join(TESTS)]),
    ]:
        engine.run(cmd, cwd=work, env=engine.env,
                   log_file=engine.log_dir / f"{pkg.name}_{step}.log").check_returncode()
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
