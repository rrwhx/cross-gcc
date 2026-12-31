import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="lmbench", version="106eafd75322", description="lmbench 本地内存、系统调用与 IPC 测试",
        git_url="https://github.com/intel/lmbench.git",
        git_ref="106eafd753226d10bfe5b542392bce44c06f3adb",
        supports_shared=False,
        build_system="custom", custom_builder="build_lmbench", pkg_type="executable",
        install_files={name: "/usr/bin/" + name for name in (
            "lat_mem_rd", "lat_pagefault", "lat_ctx", "lat_syscall", "lat_pipe",
            "lat_proc", "lat_mmap", "bw_mem", "bw_pipe", "tlb")},
    )


def build(engine, pkg, src, work, dest, result):
    def run(*cmd):
        engine.run(list(cmd), cwd=work, env=engine.env).check_returncode()

    run("cp", "-R", src / "src", "bench")
    # 仅在构建副本中去掉未使用的 SunRPC 头文件和声明。
    run("sed", "-i", "-e", "/^#define PORTMAP/d", "-e", "/^#include.*rpc\\//d",
        "-e", "/^extern char .*rpc_xact/d", "bench/bench.h")
    cc = [engine.env["CC"], "-O2", "-std=gnu99", "-DHAVE_SCHED_SETAFFINITY"]
    objects = ("lib_mem", "lib_timing", "lib_stats", "lib_sched", "lib_debug", "getopt")
    run(*cc, "-c", *(f"bench/{item}.c" for item in objects))
    for name in pkg.install_files:
        run(*cc, "-static", f"bench/{name}.c", *(item + ".o" for item in objects),
            "-lm", "-o", name)
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
