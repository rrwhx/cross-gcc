"""上游 FFTW 自带的变换速度和精度测试。"""


def recipe(PackageDef):
    return PackageDef(
        name="fftw-bench", version="3.3.11", description="FFTW 双精度变换基准",
        source_url="https://www.fftw.org/fftw-{ver}.tar.gz",
        build_system="autotools", pkg_type="executable", supports_shared=False,
        configure_args=["--disable-fortran", "--disable-doc"],
        static_link_exe=False, has_install_target=False,
        # libtool 只在链接测试程序时使用 -all-static。
        post_build_steps=[dict(dir="tests", target="bench", rm_first=True,
                               args=["AM_LDFLAGS=-all-static"])],
        install_files={"tests/bench": "/usr/bin/fftw-bench"},
    )
