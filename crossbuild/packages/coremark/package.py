def recipe(PackageDef):
    return PackageDef(
        products=("coremark",),
        name="coremark",
        version="main",
        description="EEMBC CoreMark CPU 基准测试",
        git_url="https://github.com/eembc/coremark.git",
        git_ref="96a71e474305e2ba177bcc5427a46f5429582bc8",
        build_system="make",
        pkg_type="executable", program="coremark",
        # PORT_DIR=posix: 默认按宿主 uname 检测, 交叉编译语义不符
        # compile 目标: 默认 run 目标会执行二进制, 交叉下不可运行
        make_args=["PORT_DIR=posix", "compile", "OPATH=out/"],
        # XCFLAGS 是 coremark 自己的追加标志入口; PERFORMANCE_RUN=1 为标准测试种子
        link_args_auto=False,
        static_args=["XCFLAGS=-static -DPERFORMANCE_RUN=1"],
        supports_shared=False,
        # coremark 无 install 目标, 产物名为 coremark.exe, 靠声明式安装重命名
        # 装到 usr/bin 以保持发布树的 FHS 层次一致
        # (initramfs 内放 /root/coremark 是 build-busybox.sh 的职责, 与此无关)
        has_install_target=False,
        install_files={"out/coremark.exe": "/usr/bin/coremark"},
        release_default=True,
    )


def configure(pkg, args):
    # CoreMark 默认 PORT_CFLAGS=-O2，并会在跑分结果中显示该值。
    if args.flags:
        pkg.static_args[0] += " " + " ".join(args.flags)
