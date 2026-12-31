def recipe(PackageDef):
    return PackageDef(
        products=("file", "libmagic", "magic.mgc"),
        name="file",
        version="master",
        description="file(1) 文件类型识别 (libmagic)",
        git_url="https://github.com/file/file.git",
        build_system="autotools",
        pkg_type="executable",
        # 仓库只有 configure.ac, 需先 autoreconf -fi 生成 configure
        autoreconf=True, note="交叉构建时需要对应版本的宿主 file，注意安装 magic 数据",
        link_args_auto=False,
        static_args=["--disable-shared", "--enable-static"],
        shared_args=["--enable-shared"],
        # 链接由 libtool 代理, 它会吞掉 LDFLAGS=-static, 所以不走通用注入;
        # 改为构建后用 libtool 自己的 -all-static 重链 (经 AM_LDFLAGS 传入,
        # Makefile.am 未定义 AM_LDFLAGS, 命令行覆盖无副作用)
        static_link_exe=False,
        post_build_steps=[{"dir": "src", "target": "file", "static_only": True,
                           "rm_first": True, "args": ["AM_LDFLAGS=-all-static"]}],
    )
