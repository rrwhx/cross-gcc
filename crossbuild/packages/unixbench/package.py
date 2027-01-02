"""预编译 UnixBench 非图形套件，保留上游 Perl 调度、计时和评分。"""
from pathlib import Path

import artifacts
import recipes


def recipe(PackageDef):
    pkg = recipes.unixbench(PackageDef, "unixbench", "6.0.1", "UnixBench 非图形套件与系统综合指数")
    pkg.copy_source = True
    pkg.linux_only = True
    pkg.products = ("unixbench",)
    pkg.note = "运行完整套件需要 Perl 和系统命令，支持直接运行独立静态子项"
    # 和上游 Makefile 的 BINS 保持一致，避免把 int、long、pipe 等装进系统 PATH。
    programs = ("arithoh register short int long float double hanoi syscall context1 pipe "
                "spawn execl dhry2 dhry2reg looper fstime whetstone-double").split()
    pkg.install_files = {f"UnixBench/pgms/{name}": f"/usr/libexec/unixbench/bin/{name}"
                         for name in programs}
    return pkg


def build(engine, pkg, src, work, dest, result):
    suite = src / "UnixBench"
    # 避免上游根据宿主的 uname 选择 -march=native。dhry2 的规则不会传递 LDFLAGS。
    cmd = ["make", f"-j{engine.jobs}", "programs", f"CC={engine.env['CC']}",
           "UB_GCC_OPTIONS=-O3 -ffast-math -static", "HZ=100"]
    engine.run(cmd, cwd=suite, env=engine.env,
               log_file=engine.log_dir / "unixbench_build.log").check_returncode()
    if not engine.install:
        return
    artifacts.install_declared(engine, pkg, src, dest)
    root = dest / "usr/libexec/unixbench"
    engine.run(["cp", "-R", "Run", "README", "USAGE", "testdir", root],
               cwd=suite, env=engine.env).check_returncode()
    engine.run(["cp", "pgms/multi.sh", "pgms/tst.sh", "pgms/index.base", "pgms/unixbench.logo",
                root / "bin"], cwd=suite, env=engine.env).check_returncode()
    engine.run(["install", "-Dm755", Path(__file__).with_name("unixbench.sh"), dest / "usr/bin/unixbench"],
               cwd=work, env=engine.env).check_returncode()
