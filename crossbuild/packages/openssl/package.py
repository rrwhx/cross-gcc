"""构建供目标程序静态链接的 OpenSSL LTS 库，不使用宿主机的 OpenSSL。"""

PLATFORMS = {
    "x86_64": "linux-x86_64", "i686": "linux-x86", "i386": "linux-x86",
    "aarch64": "linux-aarch64", "riscv64": "linux64-riscv64",
    "loongarch64": "linux64-loongarch64",
}


def recipe(PackageDef):
    return PackageDef(
        products=("libcrypto.a", "libssl.a", "openssl/*.h"),
        name="openssl", version="3.5.10", description="OpenSSL LTS 静态开发库",
        source_url="https://github.com/openssl/openssl/releases/download/openssl-{ver}/openssl-{ver}.tar.gz",
        build_system="custom", custom_builder="build_openssl", supports_shared=False, release_default=True,
        arches=tuple(PLATFORMS), linux_only=True,
    )


def build(engine, pkg, src, work, dest, result):
    cpu = engine.args.cpu
    # 在源码树外生成 Makefile。静态库使用内置 provider，不依赖外部模块。
    stages = [
        ("configure", ["perl", src / "Configure", PLATFORMS[cpu],
                       "--prefix=/usr", "--openssldir=/etc/ssl", "--libdir=lib",
                       "no-shared", "no-dso", "no-module", "no-apps", "no-tests", "no-docs"]),
        ("build", ["make", f"-j{engine.jobs}", "build_libs"]),
    ]
    if engine.install:
        stages.append(("install", ["make", "install_dev", f"DESTDIR={dest}"]))
    for stage, cmd in stages:
        engine.run(cmd, cwd=work, env=engine.env,
                   log_file=engine.log_dir / f"openssl_{stage}.log").check_returncode()
