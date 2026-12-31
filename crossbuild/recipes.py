"""多个配方共享的编译、安装和依赖定位步骤。"""
from pathlib import Path

import artifacts

JSON_DRIVER = Path(__file__).parent / "packages/jsonbench.cpp"


def program(engine, pkg, work, dest, args, *, cxx=False):
    """直接编译可执行程序，不往输入目录写入中间文件。"""
    compiler = engine.env["CXX" if cxx else "CC"]
    cmd = [compiler, *args, "-o", pkg.name]
    engine.run(cmd, cwd=work, env=engine.env,
               log_file=engine.log_dir / f"{pkg.name}_build.log").check_returncode()
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)


def multichase(PackageDef, name):
    return PackageDef(
        name=name, version="cf7a39dfe03f", description=f"Google {name} 内存访存测试",
        git_url="https://github.com/google/multichase.git", source_group="google-multichase",
        git_ref="cf7a39dfe03f01d3986dec77350e07ddc523c945",
        build_system="make", pkg_type="executable", supports_shared=False,
        # 禁止从宿主 /proc/cpuinfo 推导目标 ISA。
        make_args=[name, "CAP=", "CFLAGS=-std=gnu99 -O3 -fomit-frame-pointer -fno-unroll-loops -pthread"],
        link_args_auto=False, static_link_exe=False, has_install_target=False,
        install_files={name: "/usr/bin/" + name},
    )


def unixbench(PackageDef, name, version, description, single_file=""):
    return PackageDef(
        name=name, version=version, description=description, single_file=single_file,
        git_url="https://github.com/kdlucas/byte-unixbench.git", source_group="byte-unixbench",
        git_ref="357c27188a54d3963bc4372dc7bf5c545e89e0fd",
        supports_shared=False, pkg_type="executable",
        build_system="custom", custom_builder="build_" + name,
        install_files={name: "/usr/bin/" + name},
    )


def json_benchmark(engine, pkg, work, dest, extra):
    program(engine, pkg, work, dest, ["-O3", "-static", "-std=c++17", "-pthread",
                                     JSON_DRIVER, *extra], cxx=True)


def zlib_build(args):
    root = Path(args.dependency_dirs["zlib"])
    for name in ("zlib.h", "zconf.h", "libz.a" if args.static else ""):
        if name and not (root / name).is_file():
            raise ValueError(f"本次 zlib 构建缺少 {root / name}")
    return root
