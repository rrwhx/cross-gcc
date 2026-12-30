def recipe(PackageDef):
    return PackageDef(
        name="node",
        version="main",
        description="Node.js 运行时 (全静态)",
        git_url="https://github.com/nodejs/node.git",
        build_system="autotools",
        pkg_type="executable",
        # node 的 configure 是 Python 脚本, 不认 --host/--enable-static
        host_arg="",
        link_args_auto=False,
        # --fully-static: node 自己的全静态开关
        # --openssl-no-asm: 静态链接下绕开 OpenSSL 汇编导致的链接问题
        static_args=["--fully-static", "--openssl-no-asm"],
        static_link_exe=False,  # 已由 --fully-static 处理
        supports_shared=False,
    )
