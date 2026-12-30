import os


def recipe(PackageDef):
    return PackageDef(
        name="lzbench",
        version="2.5",
        description="内存压缩和解压基准测试",
        archive_ext="tar.gz",
        build_system="make",
        pkg_type="executable",
        # 只用源码包中的 C/C++ 编解码器，避免因宿主安装了 Cargo 或 Zig 改变构建内容。
        make_args=["lzbench", "HAVE_CARGO=0", "HAVE_ZIG=0"],
        link_args_auto=False,
        static_link_exe=False,
        static_args=["BUILD_STATIC=1"],
        shared_args=["BUILD_STATIC=0"],
        has_install_target=False,
        install_files={"lzbench": "/usr/bin/lzbench"},
    )


def configure(pkg, args):
    if (args.target.split("-")[0] or os.uname().machine) == "loongarch64":
        # 只对内置 Brotli 禁用 LoongArch 不支持的 model("small")。
        pkg.make_args.append("BROTLI_FLAGS=-Ilz+entropy/brotli/include '-Dmodel(x)='")
