"""Redis 核心服务、客户端和上游压测工具，复用源码包中的依赖。"""


def recipe(PackageDef):
    return PackageDef(
        name="redis", version="8.12.2", description="Redis 服务端、命令行和内置性能测试",
        source_url="https://download.redis.io/releases/redis-{ver}.tar.gz",
        build_system="make", pkg_type="executable", supports_shared=False, linux_only=True,
        # 全局 LDFLAGS=-static 会破坏依赖项 xxHash 的共享库构建。
        link_args_auto=False, static_link_exe=False, static_args=["REDIS_LDFLAGS=-static"],
        has_install_target=False,
        make_args=["-C", "src", "MALLOC=libc", "USE_SYSTEMD=no", "BUILD_TLS=no",
                   "OPTIMIZATION=-O2", "redis-server", "redis-cli", "redis-benchmark"],
        install_files={f"src/{name}": f"/usr/bin/{name}"
                       for name in ("redis-server", "redis-cli", "redis-benchmark")},
        note="使用 libc 分配器，关闭 TLS、systemd 和附加模块",
    )


def configure(pkg, args):
    pkg.make_args.append("uname_M=" + args.cpu)
