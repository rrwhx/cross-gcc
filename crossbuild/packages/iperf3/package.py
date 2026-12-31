def recipe(PackageDef):
    return PackageDef(
        products=("iperf3", "libiperf"),
        name="iperf3",
        version="3.22.1",
        description="网络吞吐量测试",
        archive_ext="tar.gz",
        archive_stem="iperf-{ver}",
        pkg_type="executable",
        build_system="autotools",
        configure_args=["--without-openssl", "--without-sctp"],
        # QEMU User 11.0 将 TCP_CONGESTION 字符串按整数返回，导致 -J 输出损坏。
        # 3.22.1 的 TCP_USER_TIMEOUT 分支也依赖前一选项声明的 saved_errno。
        static_args=["--enable-static-bin", "iperf3_cv_header_tcp_congestion=no",
                     "iperf3_cv_header_tcp_user_timeout=no"],
        static_link_exe=False,
        supports_shared=False,
        release_default=True,
    )
