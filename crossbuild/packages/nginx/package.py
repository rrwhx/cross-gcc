"""精简的静态 HTTP 服务器，仅交叉配置探测需要 QEMU User。"""
import os
import shutil

import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="nginx", version="1.30.9", description="Nginx 静态 HTTP 服务器",
        git_url="https://github.com/nginx/nginx.git",
        git_ref="21dca23bb2faa1addffc4ba9b8fa0ff0e41f0a25",
        build_system="custom", custom_builder="build_nginx", copy_source=True,
        pkg_type="executable", linux_only=True, supports_shared=False, release_default=True,
        install_files={"objs/nginx": "/usr/bin/nginx"},
        note="仅提供二进制，无 TLS、PCRE、rewrite、gzip 和基本认证。跨架构构建需 qemu-<架构>",
    )


def build(engine, pkg, src, work, dest, result):
    def run(step, cmd):
        engine.run(cmd, cwd=src, env=engine.env,
                   log_file=engine.log_dir / f"nginx_{step}.log").check_returncode()

    cpu = engine.args.cpu
    if cpu != os.uname().machine:
        runner = "qemu-" + {"i686": "i386"}.get(cpu, cpu)
        if not shutil.which(runner, path=engine.env["PATH"]):
            raise RuntimeError(f"Nginx 配置探测需将 {runner} 加入 PATH")
        # 只改任务副本。让 configure 在目标架构上探测特性和类型大小，无需系统注册 binfmt。
        run("machine", ["sed", "-i", f"s/NGX_MACHINE=`uname -m.*/NGX_MACHINE={cpu}/", "auto/configure"])
        run("probe", ["sed", "-i",
                      "-e", rf"s|/bin/sh -c \$NGX_AUTOTEST|{runner} $NGX_AUTOTEST|g",
                      "-e", rf"s|`\$NGX_AUTOTEST`|`{runner} $NGX_AUTOTEST`|g",
                      "auto/feature", "auto/types/sizeof"])
    # 首次编译器探测早于 --with-ld-opt 生效，探测程序也要静态链接。
    run("configure", ["./auto/configure", "--with-cc=" + engine.env["CC"] + " -static",
                      "--without-http_rewrite_module", "--without-http_auth_basic_module",
                      "--without-http_gzip_module", "--without-pcre"])
    run("build", ["make", f"-j{engine.jobs}"])
    if engine.install:
        artifacts.install_declared(engine, pkg, src, dest)
