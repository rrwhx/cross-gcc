import os


def recipe(PackageDef):
    return PackageDef(
        products=("brotli", "libbrotlienc", "libbrotlidec", "libbrotlicommon"),
        name="brotli",
        version="1.2.1",
        description="Brotli 压缩工具和编解码库",
        archive_ext="tar.gz",
        build_system="cmake",
        pkg_type="executable",
        cmake_args=["-DBROTLI_DISABLE_TESTS=ON"],
        release_default=True,
    )


def configure(pkg, args):
    if args.cpu == "loongarch64":
        # LoongArch GCC 支持 model 属性，但不接受 Brotli 使用的 "small"。
        flags = os.environ.get("CFLAGS", "")
        pkg.env_extra["CFLAGS"] = f"{flags} '-Dmodel(x)='".strip()
