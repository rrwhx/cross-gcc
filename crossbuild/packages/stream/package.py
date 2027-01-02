"""STREAM 单线程内存带宽测试，使用上游默认数组大小和循环次数。"""
import recipes


def recipe(PackageDef):
    return PackageDef(
        name="stream", version="5.10", description="STREAM 内存带宽测试",
        git_url="https://github.com/jeffhammond/STREAM.git",
        git_ref="6703f7504a38a8da96b353cadafa64d3c2d7a2d3", single_file="stream.c",
        build_system="custom", custom_builder="build_stream", pkg_type="executable",
        supports_shared=False, install_files={"stream": "/usr/bin/stream"},
        note="默认三个 1000 万元素的双精度数组，共约 229 MiB",
    )


def build(engine, pkg, src, work, dest, result):
    recipes.program(engine, pkg, work, dest, ["-O3", "-static", src / "stream.c", "-lm"])
