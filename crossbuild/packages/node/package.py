"""从 Node.js 的正式源码包构建单个静态运行时。"""
import hashlib
import os
from pathlib import Path
import shutil

import artifacts

CPUS = {"x86_64": "x64", "aarch64": "arm64", "riscv64": "riscv64", "loongarch64": "loong64"}


def recipe(PackageDef):
    return PackageDef(
        name="node", version="26.15.1", description="静态 Node.js LTS 运行时",
        source_url="https://nodejs.org/dist/v{ver}/node-v{ver}.tar.xz",
        build_system="custom", custom_builder="build_node", copy_source=True,
        pkg_type="executable", supports_shared=False,
        arches=tuple(CPUS), linux_only=True, job_memory_mb=2048,
        note="需宿主 C++20 和 Ninja，LoongArch64 关闭 JIT",
        install_files={"out/Release/node": "/usr/bin/node"},
    )


def preflight(pkg, args):
    if args.fetch or args.dry_run:
        return
    args.node_host = {}
    # GYP 需要本机编译器生成并运行 Torque 等工具，不能继承目标编译器前缀。
    for key, default in (("CC", "cc"), ("CXX", "c++"), ("AR", "ar")):
        host = os.environ.get(key + "_host") or os.environ.get("HOST" + key) or default
        compiler = shutil.which(host)
        if not compiler:
            raise ValueError(f"找不到宿主工具 {host}")
        args.node_host[key + "_host"] = compiler
    if not shutil.which("ninja"):
        raise ValueError("Node.js 需要宿主 Ninja")


def build(engine, pkg, src, work, dest, result):
    cpu = engine.args.cpu
    env = dict(engine.env, **engine.args.node_host)
    result.inputs.update(host_cc=env["CC_host"], host_cxx=env["CXX_host"])
    if cpu == "riscv64" and pkg.version == "26.15.1":
        # GCC 内联后可能未导出 Maglev 需要的模板实例，宿主快照生成器也会链接它。
        patch = Path(__file__).with_name("riscv64-maglev.patch")
        engine.run(["patch", "--batch", "-p1", "-i", patch], cwd=src, env=env).check_returncode()
        result.inputs["patch_sha256"] = hashlib.sha256(patch.read_bytes()).hexdigest()
    cmd = ["./configure", "--dest-os=linux", "--dest-cpu=" + CPUS[cpu],
           "--fully-static", "--openssl-no-asm", "--without-npm", "--ninja"]
    if not engine.native:
        cmd.append("--cross-compiling")
    if cpu == "loongarch64":
        # 该版本的 LoongArch JIT 在 QEMU User 下运行脚本时崩溃，使用内置解释器。
        cmd.append("--v8-options=--jitless")
    if int(pkg.version.split(".")[0]) >= 26:
        # 避免根据宿主 Rust 工具链的安装情况改变产物或误链接宿主库。
        cmd.append("--v8-disable-temporal-support")
    engine.run(cmd, cwd=src, env=env, log_file=engine.log_dir / "node_configure.log").check_returncode()
    engine.run(["ninja", "-C", "out/Release", "-j", str(engine.jobs), "node"],
               cwd=src, env=env, log_file=engine.log_dir / "node_build.log").check_returncode()
    if engine.install:
        artifacts.install_declared(engine, pkg, src, dest)
