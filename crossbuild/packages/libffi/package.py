def recipe(PackageDef):
    return PackageDef(
        products=("libffi", "ffi.h"),
        name="libffi", version="3.8.3", description="外部函数调用库，供 Python ctypes 使用",
        source_url="https://github.com/libffi/libffi/releases/download/v{ver}/libffi-{ver}.tar.gz",
        build_system="autotools", pkg_type="library",
        configure_args=["--disable-docs", "--disable-multi-os-directory"],
    )
