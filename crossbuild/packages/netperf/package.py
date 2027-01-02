"""预编译 Netperf 客户端和服务端。"""
import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="netperf", version="2.7.1", description="Netperf 网络吞吐量和请求响应测试",
        git_url="https://github.com/HewlettPackard/netperf.git",
        git_ref="afc51ff9764741da4ed6702651fba9d9c23f8557",
        build_system="custom", custom_builder="build_netperf", copy_source=True,
        pkg_type="executable", supports_shared=False, linux_only=True,
        install_files={"src/netperf": "/usr/bin/netperf", "src/netserver": "/usr/bin/netserver"},
    )


def build(engine, pkg, src, work, dest, result):
    # 上游的 config.sub 不识别 RISC-V，生成 configure 时同时更新并加载自带的 m4 宏。
    env = dict(engine.env, CFLAGS="-O2 -std=gnu17 -D_GNU_SOURCE", LDFLAGS="-static")
    configure = ["./configure", "--prefix=/usr", "--enable-unixdomain", "--enable-histogram"]
    if not engine.native:
        configure.append("--host=" + engine.target)
    for step, cmd in [
        ("autoreconf", ["autoreconf", "-fi", "-I", "src/missing/m4"]),
        ("configure", configure),
        ("build", ["make", "-C", "src", f"-j{engine.jobs}"]),
    ]:
        engine.run(cmd, cwd=src, env=env,
                   log_file=engine.log_dir / f"netperf_{step}.log").check_returncode()
    if engine.install:
        artifacts.install_declared(engine, pkg, src, dest)
