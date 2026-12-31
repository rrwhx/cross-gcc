"""使用 WebKitGTK 正式源码包的 JSCOnly 端口，静态链接 JavaScriptCore 和目标 ICU。"""
import hashlib
import os
from pathlib import Path
import shlex
import subprocess

import artifacts

HERE = Path(__file__).resolve().parent
# Debian libicu-dev 的目标静态库和配套头文件，只解包到构建目录。
ICU = {
    "x86_64": ("76.1-4_amd64", "856ea1b86a008d71d3ffaf6a4a465ff38edf3a257ebab3f0222ce05fe94a5c1a"),
    "aarch64": ("76.1-4_arm64", "e54f87e1342e70d996a178d2fd26880ef53e4f7ccffc837c821816982e3e90c3"),
    "riscv64": ("76.1-4_riscv64", "6ae73e56978e984e782c8c3e8365fc776741cdb17b66d5ba7d575b28cfd26c94"),
    "loongarch64": ("79.1-2_loong64", "ea1fee4e10a7329b8d1150feb85a49161bf3add0fea22c499c46988cb6af4277"),
}


def recipe(PackageDef):
    return PackageDef(
        name="jsc", version="2.54.6", description="静态 JavaScriptCore 命令行工具",
        source_url="https://webkitgtk.org/releases/webkitgtk-{ver}.tar.xz",
        build_system="custom", custom_builder="build_jsc",
        pkg_type="executable", supports_shared=False,
        arches=tuple(ICU), linux_only=True, glibc_only=True, job_memory_mb=4096,
        note="需宿主 C++23 和 Ninja，预取目标 ICU 或使用 JSC_ICU_ROOT",
        install_files={"build_static/bin/jsc": "/usr/bin/jsc"},
    )


def preflight(pkg, args):
    if os.environ.get("JSC_ICU_ROOT"):
        root = Path(os.environ["JSC_ICU_ROOT"]).resolve(strict=True)
        icu_lib(root, args.target or f"{args.cpu}-linux-gnu")


def prefetch(engine, pkg):
    if engine.env.get("JSC_ICU_ROOT"):
        return
    version, digest = ICU[engine.args.cpu]
    name = f"libicu-dev_{version}.deb"
    url = "https://deb.debian.org/debian/pool/main/i/icu/" + name
    archive = engine.download_dir / name
    subprocess.run(["bash", "-c", 'set -eu; source "$1"; download "$2" "$3"',
                    "jsc-icu", HERE.parents[2] / "lib.sh", url, archive], env=engine.env, check=True)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
        raise ValueError(f"ICU 归档校验失败: {archive}")
    engine.icu_archive = archive
    if engine.recorder:
        engine.recorder.result.inputs.update(icu_url=url, icu_sha256=digest)


def icu_lib(root, target):
    lib = root / "lib" / target
    if not lib.is_dir():
        lib = root / "lib"
    libs = {name: lib / f"libicu{name}.a" for name in ("i18n", "uc", "data")}
    for required in [root / "include/unicode/uversion.h", *libs.values()]:
        if not required.is_file():
            raise ValueError(f"缺少目标 ICU 文件: {required}")
    return libs


def build(engine, pkg, src, work, dest, result):
    cpu = engine.args.cpu
    target = engine.target or f"{cpu}-linux-gnu"
    if engine.env.get("JSC_ICU_ROOT"):
        root = Path(engine.env["JSC_ICU_ROOT"]).resolve(strict=True)
    else:
        engine.run(["dpkg-deb", "-x", engine.icu_archive, work / "icu"], env=engine.env).check_returncode()
        root = work / "icu/usr"
    libs = icu_lib(root, target)
    result.inputs.update(icu_root=str(root))
    if cpu == "riscv64":
        # WebKit 强制启用了缺少指令处理的 Wasm。保留归档中的符号链接，仅修改任务副本。
        engine.run(["cp", "-RP", src, work / "source"], env=engine.env).check_returncode()
        src = work / "source"
        patch = HERE / "riscv64-cloop.patch"
        engine.run(["patch", "--batch", "-p1", "-i", patch], cwd=src, env=engine.env).check_returncode()
        result.inputs["patch_sha256"] = hashlib.sha256(patch.read_bytes()).hexdigest()
    cmd = ["cmake", "-S", str(src), "-B", "build_static", "-G", "Ninja", "-DPORT=JSCOnly",
           "-DCMAKE_BUILD_TYPE=Release", "-DCMAKE_CXX_FLAGS_RELEASE=-O2 -DNDEBUG",
           "-DENABLE_STATIC_JSC=ON", "-DCMAKE_EXE_LINKER_FLAGS=-static",
           "-DUSE_SYSTEM_MALLOC=ON", "-DUSE_MIMALLOC=OFF",
           "-DCMAKE_C_COMPILER=" + engine.env["CC"], "-DCMAKE_CXX_COMPILER=" + engine.env["CXX"],
           f"-DICU_INCLUDE_DIR={root}/include"]
    cmd.extend(f"-DICU_{name.upper()}_LIBRARY_RELEASE={path}" for name, path in libs.items())
    # WebKit 默认按共享库顺序链接，静态库需要在 uc 之后再次解析 data。
    cmd.append("-DCMAKE_CXX_STANDARD_LIBRARIES=" + shlex.quote(str(libs["data"])))
    if not engine.native:
        cmd.extend(["-DCMAKE_SYSTEM_NAME=Linux", f"-DCMAKE_SYSTEM_PROCESSOR={cpu}",
                    "-DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER", "-DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY",
                    "-DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY", "-DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY"])
        if engine.sysroot:
            cmd.extend([f"-DCMAKE_SYSROOT={engine.sysroot}", f"-DCMAKE_FIND_ROOT_PATH={engine.sysroot}"])
    if cpu in ("riscv64", "loongarch64"):
        # 这两个目标使用可移植解释器，不编译架构相关的 JIT 和 Wasm 汇编。
        cmd.extend(["-DENABLE_C_LOOP=ON", "-DENABLE_JIT=OFF", "-DENABLE_DFG_JIT=OFF",
                    "-DENABLE_FTL_JIT=OFF", "-DENABLE_SAMPLING_PROFILER=OFF", "-DENABLE_WEBASSEMBLY=OFF",
                    "-DENABLE_WEBASSEMBLY_BBQJIT=OFF", "-DENABLE_WEBASSEMBLY_OMGJIT=OFF"])
    engine.run(cmd, cwd=work, env=engine.env, log_file=engine.log_dir / "jsc_configure.log").check_returncode()
    engine.run(["ninja", "-C", "build_static", "-j", str(engine.jobs), "jsc"], cwd=work,
               env=engine.env, log_file=engine.log_dir / "jsc_build.log").check_returncode()
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
