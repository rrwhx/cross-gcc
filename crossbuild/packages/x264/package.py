def recipe(PackageDef):
    return PackageDef(
        products=("x264", "libx264"),
        name="x264",
        version="master",
        description="H.264/AVC 编码器",
        git_url="https://code.videolan.org/videolan/x264.git",
        git_ref="0480cb05fa188d37ae87e8f4fd8f1aea3711f7ee",
        build_system="autotools",
        pkg_type="executable", program="x264",
        # x264 手写 configure: 认 --host, 但工具链靠 --cross-prefix;
        # 静态可执行文件需 --extra-ldflags=-static (--enable-static 仅管库)
        cross_prefix_arg="--cross-prefix={target}-",
        link_args_auto=False,
        static_args=["--enable-static", "--extra-ldflags=-static"],
        shared_args=["--enable-shared"],
        supports_static_libs=True,
        static_link_exe=False,  # 已由 --extra-ldflags 处理, 无需重复注入
    )


def configure(pkg, args):
    if args.static_libs:
        pkg.static_args = ["--enable-static"]
