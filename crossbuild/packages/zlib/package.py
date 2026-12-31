def recipe(PackageDef):
    return PackageDef(
        products=("libz", "zlib.h", "zconf.h"),
        name="zlib",
        version="1.3.2",
        description="通用压缩库",
        archive_ext="tar.xz",
        build_system="autotools",
        pkg_type="library",
        # zlib 为手写 configure: 遇到不认识的选项会直接报错退出,
        # 既不认 --host 也不认 --enable-static/--disable-shared; 交叉靠 CC 与 CHOST
        host_arg="",
        link_args_auto=False,
        static_args=["--static"],
        release_default=True,
    )


def configure(pkg, args):
    # 仅构建静态库，避免 --no-install 收集动态链接的上游示例程序。
    if args.static:
        pkg.make_args.append("libz.a")
    # 不声明 CHOST 时，zlib 会按构建主机的 uname 选择链接参数。
    if not args.native and args.target:
        pkg.env_extra["CHOST"] = args.target
