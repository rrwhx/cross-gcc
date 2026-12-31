def recipe(PackageDef):
    return PackageDef(
        name="multichase", version="cf7a39dfe03f", description="Google multichase 内存访存测试",
        git_url="https://github.com/google/multichase.git",
        git_ref="cf7a39dfe03f01d3986dec77350e07ddc523c945",
        build_system="make", pkg_type="executable", supports_shared=False,
        # 不使用宿主 /proc/cpuinfo 选择目标 ISA；允许上游的通用 cpu_relax 回退。
        make_args=["multichase", "CAP=", "CFLAGS=-std=gnu99 -O3 -fomit-frame-pointer -fno-unroll-loops -pthread"],
        link_args_auto=False, static_link_exe=False, has_install_target=False,
        install_files={"multichase": "/usr/bin/multichase"},
    )
