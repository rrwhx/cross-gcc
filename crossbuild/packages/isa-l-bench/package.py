"""只构建 ISA-L 的独立性能程序，避免交叉构建时执行目标程序。"""


def recipe(PackageDef):
    return PackageDef(
        name="isa-l-bench", version="2.32.1", description="ISA-L 纠删码和 CRC 吞吐测试",
        source_url="https://github.com/intel/isa-l/archive/refs/tags/v{ver}.tar.gz",
        build_system="autotools", pkg_type="executable", supports_shared=False,
        arches=("x86_64", "aarch64", "riscv64"), linux_only=True,
        autoreconf=True, has_install_target=False, static_link_exe=False,
        make_args=["erasure_code/erasure_code_perf", "crc/crc32_ieee_perf", "AM_LDFLAGS=-all-static"],
        install_files={"erasure_code/erasure_code_perf": "/usr/bin/erasure_code_perf",
                       "crc/crc32_ieee_perf": "/usr/bin/crc32_ieee_perf"},
        note="x86_64 需要 nasm",
    )
