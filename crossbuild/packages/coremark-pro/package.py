import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="coremark-pro", version="4832cc67b092", description="CoreMark-Pro Linux 64 位九项负载",
        git_url="https://github.com/eembc/coremark-pro.git",
        git_ref="4832cc67b0926c7a80a4b7ce0ce00f4640ea6bec",
        supports_shared=False,
        build_system="custom", custom_builder="build_coremark_pro", pkg_type="executable",
        install_files={name + ".exe": "/usr/bin/" + name + ".exe" for name in (
            "cjpeg-rose7-preset", "core", "linear_alg-mid-100x100-sp", "loops-all-mid-10k-sp",
            "nnet_test", "parser-125k", "radix2-big-64k", "sha-test", "zip-test")},
    )


def build(engine, pkg, src, work, dest, result):
    def run(*cmd):
        engine.run(list(cmd), cwd=work, env=engine.env).check_returncode()

    if engine.target and engine.target.split("-")[0] not in ("x86_64", "riscv64", "aarch64", "loongarch64"):
        raise ValueError("CoreMark-Pro 配方要求 Linux LP64")
    run("cp", "-R", src, "suite")
    cc = engine.env["CC"]
    run("make", "-C", "suite", f"-j{engine.jobs}", "TARGET=linux64", "CC=" + cc,
        "LD=" + cc, "AR=" + engine.env.get("AR", "ar"), "LINKER_FLAGS=-static", "build")
    for name in pkg.install_files:
        run("cp", "suite/builds/linux64/gcc64/bin/" + name, name)
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
