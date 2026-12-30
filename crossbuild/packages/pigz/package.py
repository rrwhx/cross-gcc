from pathlib import Path
import shlex


def recipe(PackageDef):
    return PackageDef(
        name="pigz",
        version="2.8",
        description="多线程 gzip 压缩工具",
        archive_ext="tar.gz",
        build_system="make",
        pkg_type="executable",
        dependencies=["zlib"],
        has_install_target=False,
        install_files={"pigz": "/usr/bin/pigz", "unpigz": "/usr/bin/unpigz"},
        release_default=True,
    )


def configure(pkg, args):
    # 直接引用本次构建的目标 zlib，未安装时也能使用，并避免误用宿主库。
    root = Path(args.dependency_dirs["zlib"])
    library = shlex.quote(str(root / "libz.a")) if args.static else f"-L{shlex.quote(str(root))} -lz"
    pkg.make_args = ["pigz", f"CPPFLAGS=-I{shlex.quote(str(root))}", f"LIBS=-lm -lpthread {library}"]
