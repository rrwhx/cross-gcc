"""构建可搬迁的 Linux CPython 及配套标准库，默认完全静态链接。"""
import hashlib
import os
from pathlib import Path
import shlex
import sys

import artifacts

HERE = Path(__file__).resolve().parent
# 更新时核对 https://pypi.org/project/tzdata/#files 中通用 wheel 的版本和摘要。
TZDATA_VERSION = "2026.6"
TZDATA_WHEEL = f"tzdata-{TZDATA_VERSION}-py2.py3-none-any.whl"
TZDATA_URL = f"https://files.pythonhosted.org/packages/py2.py3/t/tzdata/{TZDATA_WHEEL}"
TZDATA_SHA256 = "0a10eec6e13ef16b627fabed9a5f2ba61a62b1c67f327305f4e7e412a70b4aec"


def recipe(PackageDef):
    return PackageDef(
        name="python", version="3.15.3", description="静态 CPython 解释器和标准库",
        source_url="https://www.python.org/ftp/python/{ver}/Python-{ver}.tar.xz",
        build_system="custom", custom_builder="build_python", pkg_type="executable",
        program="python3", supports_shared=False, linux_only=True,
        note="同时预取 tzdata，安装 Python.h、pyconfig.h 和 python3-config",
        install_files={"bin/python3": "/usr/bin/python3", "bin/python3-config": "/usr/bin/python3-config"},
        dependencies=["zlib", "bzip2", "xz", "zstd", "sqlite3", "libffi", "openssl"],
    )


def prefetch(engine, pkg):
    # 与 CPython 一同预取，构建和重放都只读取已缓存的 wheel。
    wheel = engine.download_dir / TZDATA_WHEEL
    tzdata = type(pkg)(name="tzdata", version=TZDATA_VERSION, source_url=TZDATA_URL)
    tzdata.archive_source(engine.env, wheel)
    if hashlib.sha256(wheel.read_bytes()).hexdigest() != TZDATA_SHA256:
        raise RuntimeError(f"tzdata wheel 摘要不匹配，请检查下载缓存: {wheel}")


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


def install_runtime(engine, pkg, work, dest):
    """整树安装标准库、头文件和证书，清单仍逐文件记录，包括 --no-install 的产物。"""
    trees = [work / "lib", work / "include", work / "share"]
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
        engine.run(["cp", "-R", *trees, dest / "usr"], env=engine.env).check_returncode()
    for tree in trees:
        for path in tree.rglob("*"):
            if path.is_file():
                rel = str(path.relative_to(work))
                pkg.install_files[rel] = f"/usr/{rel}"


def preflight(pkg, args):
    if args.no_install or args.fetch:
        return
    usr = Path(args.install_dir) / "usr"
    if (usr / "bin/python3").exists():
        if (pkg.name == "python-dynamic") != (usr / "lib/python-runtime/python3").is_file():
            raise ValueError("静态版和动态版共用 usr/bin/python3，请分别指定 --install-dir")
    old_zip = usr / "lib" / ("python" + "".join(pkg.version.split(".")[:2]) + ".zip")
    if old_zip.exists():
        raise ValueError(f"旧标准库 {old_zip} 会优先加载，请移走它或使用新的 --install-dir")


def build(engine, pkg, src, work, dest, result):
    dynamic = not engine.static
    pyver = ".".join(pkg.version.split(".")[:2])
    prefix = dependency_prefix(engine, work, dest)
    config = [str(src / "configure"), "--disable-shared", "--disable-test-modules", "--without-ensurepip"]
    make = ["make", f"-j{engine.jobs}"]

    def run(stage, cmd, folder, env):
        engine.run(cmd, cwd=folder, env=env,
                   log_file=engine.log_dir / f"{pkg.name}_{stage}.log").check_returncode()

    # 交叉构建需要相同主次版本的本机 Python 生成冻结模块，直接使用同一份源码。
    host = work / "host"
    engine.run(["mkdir", "-p", host], env=engine.env).check_returncode()
    host_env = os.environ.copy()
    for key in ("CC", "CXX", "AR", "LD", "RANLIB", "STRIP", "CFLAGS", "CXXFLAGS", "CPPFLAGS", "LDFLAGS"):
        host_env.pop(key, None)
    host_env.update(CC=os.environ.get("CC_host", "cc"), CFLAGS="-O2 -g0")
    run("host_configure", config, host, host_env)
    # make install 的 compileall 在宿主上还需要 _struct 等扩展。
    run("host_build", [*make, "python", "sharedmods"], host, host_env)

    target = work / "target"
    engine.run(["mkdir", "-p", target], env=engine.env).check_returncode()
    env = dict(engine.env, MODULE_BUILDTYPE="static", ac_cv_file__dev_ptmx="yes",
               ac_cv_file__dev_ptc="no", ac_cv_buggy_getaddrinfo="no", LIBSQLITE3_LIBS="-lsqlite3 -lm")
    if dynamic and engine.native:
        # 避免构建机额外安装的开发包使解释器意外依赖未随包提供的共享库。
        for module in ("_curses", "_curses_panel", "_uuid", "_dbm", "_gdbm", "_tkinter"):
            env["py_cv_module_" + module] = "n/a"
    env["CPPFLAGS"] = f"-I{shlex.quote(str(prefix / 'include'))} " + env.get("CPPFLAGS", "")
    lib = prefix / "lib"
    multiarch = lib / (engine.target or f"{os.uname().machine}-linux-gnu")
    search = [f"-L{shlex.quote(str(path))}" for path in (multiarch, lib) if path.is_dir()]
    if not dynamic:
        search.insert(0, "-static")
    env["LDFLAGS"] = " ".join([*search, env.get("LDFLAGS", "")]).strip()
    args = [*config, "--prefix=/usr", f"--with-build-python={host}/python", "--without-readline",
            "--with-pkg-config=no", "--without-system-libmpdec", f"--with-openssl={prefix}"]
    if not engine.native:
        env["READELF"] = engine.reader
        args.extend([f"--build={os.uname().machine}-pc-linux-gnu", f"--host={engine.target}"])
    run("configure", args, target, env)
    # 动态版仍将标准库扩展内建，额外向第三方扩展导出 Python C API。
    export = "-Wl,--export-dynamic" if dynamic else ""
    # 独立安装树，compileall 的多进程临时文件也留在本次构建中。
    run("install", [*make, f"LINKFORSHARED={export}", f"COMPILEALL_OPTS=-j{engine.jobs}",
                    f"DESTDIR={work / 'stage'}", "install"], target, dict(env, TMPDIR=str(target)))
    result.inputs["tzdata"] = {"version": TZDATA_VERSION, "source_url": TZDATA_URL, "sha256": TZDATA_SHA256}
    run("stdlib", [sys.executable, HERE / "stdlib.py", src, prefix, work, pyver,
                   engine.download_dir / TZDATA_WHEEL], work, engine.env)
    if dynamic:
        cmd = [sys.executable, HERE.parent / "python-dynamic/runtime.py", work, engine.reader]
        if engine.args.strip and engine.install:
            cmd.append("--strip")
        run("runtime", cmd, work, engine.env)
    install_runtime(engine, pkg, work, dest)
