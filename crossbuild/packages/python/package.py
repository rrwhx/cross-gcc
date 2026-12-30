"""构建可搬迁的 Linux 静态 CPython 及配套标准库。"""
import os
from pathlib import Path
import shlex
import sys

import artifacts

HERE = Path(__file__).resolve().parent


def recipe(PackageDef):
    return PackageDef(
        name="python", version="3.15.3", description="静态 CPython 解释器和标准库",
        source_url="https://www.python.org/ftp/python/{ver}/Python-{ver}.tar.xz",
        build_system="custom", custom_builder="build_python", pkg_type="executable",
        program="python3", supports_shared=False,
        dependencies=["zlib", "bzip2", "xz", "zstd", "sqlite3", "libffi", "openssl"],
    )


def configure(pkg, args):
    major, minor, _ = pkg.version.split(".")
    archive = f"lib/python{major}{minor}.zip"
    pkg.install_files = {"bin/python3": "/usr/bin/python3", archive: f"/usr/{archive}"}


def dependency_prefix(engine, work, dest):
    if engine.install:
        return dest / "usr"
    # --no-install 仍需要组合目标库的生成头文件，临时前缀仅对本次编译可见。
    stage = work / "deps"
    for name, path in engine.args.dependency_dirs.items():
        if name in ("xz", "zstd"):
            cmd = ["cmake", "--install", path]
        elif name == "bzip2":
            for src, rel in (("libbz2.a", "lib"), ("bzlib.h", "include")):
                folder = stage / "usr" / rel
                engine.run(["mkdir", "-p", folder], env=engine.env).check_returncode()
                engine.run(["cp", Path(path) / src, folder], env=engine.env).check_returncode()
            continue
        else:
            # OpenSSL 的 Makefile 会覆盖环境中的 DESTDIR，必须用命令行变量指定。
            cmd = ["make", "-C", path, f"DESTDIR={stage}", "install_dev" if name == "openssl" else "install"]
        engine.run(cmd, env=dict(engine.env, DESTDIR=str(stage))).check_returncode()
    return stage / "usr"


def build(engine, pkg, src, work, dest, result):
    if not sys.platform.startswith("linux") or (engine.target and "-linux-" not in engine.target):
        raise ValueError("静态 Python 配方需要 Linux 宿主和目标")
    prefix = dependency_prefix(engine, work, dest)
    pyver = ".".join(pkg.version.split(".")[:2])
    config = [str(src / "configure"), "--disable-shared", "--disable-test-modules", "--without-ensurepip"]
    make = ["make", f"-j{engine.jobs}"]

    def run(stage, cmd, folder, env):
        engine.run(cmd, cwd=folder, env=env,
                   log_file=engine.log_dir / f"python_{stage}.log").check_returncode()

    # 交叉构建需要相同主次版本的本机 Python 生成冻结模块，直接使用同一份源码。
    host = work / "host"
    host.mkdir()
    host_env = os.environ.copy()
    for key in ("CC", "CXX", "AR", "LD", "RANLIB", "STRIP", "CFLAGS", "CXXFLAGS", "CPPFLAGS", "LDFLAGS"):
        host_env.pop(key, None)
    host_env.update(CC=os.environ.get("CC_host", "cc"), CFLAGS="-O2 -g0")
    run("host_configure", config, host, host_env)
    run("host_build", [*make, "python"], host, host_env)

    target = work / "target"
    target.mkdir()
    env = dict(engine.env, MODULE_BUILDTYPE="static", ac_cv_file__dev_ptmx="yes",
               ac_cv_file__dev_ptc="no", ac_cv_buggy_getaddrinfo="no", LIBSQLITE3_LIBS="-lsqlite3 -lm")
    env["CPPFLAGS"] = f"-I{shlex.quote(str(prefix / 'include'))} " + env.get("CPPFLAGS", "")
    lib = prefix / "lib"
    multiarch = lib / (engine.target or f"{os.uname().machine}-linux-gnu")
    search = [f"-L{shlex.quote(str(path))}" for path in (multiarch, lib) if path.is_dir()]
    env["LDFLAGS"] = " ".join(["-static", *search, env.get("LDFLAGS", "")]).strip()
    args = [*config, "--prefix=/usr", f"--with-build-python={host}/python", "--without-readline",
            "--with-pkg-config=no", "--without-system-libmpdec", f"--with-openssl={prefix}"]
    if not engine.native:
        env["READELF"] = engine.reader
        args.extend([f"--build={os.uname().machine}-pc-linux-gnu", f"--host={engine.target}"])
    run("configure", args, target, env)
    run("build", [*make, "LINKFORSHARED=", "python", "pybuilddir.txt"], target, env)
    run("stdlib", [sys.executable, HERE / "stdlib.py", src, target, work, pyver], work, engine.env)
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
        # CPython 通过此目录定位 exec_prefix，即使所有扩展已内建也应保留它。
        engine.run(["mkdir", "-p", dest / "usr/lib" / f"python{pyver}" / "lib-dynload"],
                   env=engine.env).check_returncode()
