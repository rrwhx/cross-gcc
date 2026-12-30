import os


def recipe(PackageDef):
    return PackageDef(
        name="gzip",
        version="1.15",
        description="GNU gzip 压缩与解压",
        archive_ext="tar.xz",
        build_system="autotools",
        pkg_type="executable",
        link_args_auto=False,
        release_default=True,
    )


def configure(pkg, args):
    if (args.target.split("-")[0] or os.uname().machine) == "aarch64":
        # 在 gzip.h 定义 head 宏前读入含同名字段的 asm/sigcontext.h。
        flags = os.environ.get("CPPFLAGS", "")
        pkg.make_args.append(f"CPPFLAGS={flags} -include config.h -include signal.h")
