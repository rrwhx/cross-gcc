"""与库使用同一份 OpenSSL 源码。独立构建命令行程序，不改变 Python 的依赖。"""
from dataclasses import replace

import artifacts
from packages.openssl.package import PLATFORMS, recipe as openssl_recipe


def recipe(PackageDef):
    return replace(openssl_recipe(PackageDef), name="openssl-speed",
                   description="OpenSSL speed 性能测试", release_default=False,
                   custom_builder="build_openssl_speed", pkg_type="executable",
                   products=("openssl",), install_files={"apps/openssl": "/usr/bin/openssl"})


def build(engine, pkg, src, work, dest, result):
    for step, cmd in [
        ("configure", ["perl", src / "Configure", PLATFORMS[engine.args.cpu], "--prefix=/usr",
                       "no-shared", "no-dso", "no-module", "no-tests", "no-docs", "-static"]),
        ("build", ["make", f"-j{engine.jobs}", "build_programs"]),
    ]:
        engine.run(cmd, cwd=work, env=engine.env,
                   log_file=engine.log_dir / f"{pkg.name}_{step}.log").check_returncode()
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
