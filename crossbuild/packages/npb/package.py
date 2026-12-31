import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="npb", version="5bc1e2c4aca0", description="NAS 并行基准 C++ 串行版 Class S",
        git_url="https://github.com/GMAP/NPB-CPP.git",
        git_ref="5bc1e2c4aca09f4ebae370b80f8f335a76e162ef",
        supports_shared=False, note="setparams 和公共对象按上游顺序串行生成",
        build_system="custom", custom_builder="build_npb", pkg_type="executable",
        install_files={f"{name}.S": f"/usr/bin/npb-{name}-S"
                       for name in ("bt", "cg", "ep", "ft", "is", "lu", "mg", "sp")},
    )


def build(engine, pkg, src, work, dest, result):
    def run(*cmd):
        engine.run(list(cmd), cwd=work, env=engine.env).check_returncode()

    run("cp", "-R", src / "NPB-SER", "suite")
    # setparams 由宿主 g++ 构建，多个目标共用生成器与公共对象，顺序构建。
    run("make", "-C", "suite", "-j1", "CLASS=S", "CC=" + engine.env["CXX"],
        "CFLAGS=-O3 -std=c++14", "CLINKFLAGS=-static", "UCC=g++",
        *(name.split(".")[0] for name in pkg.install_files))
    for name in pkg.install_files:
        run("cp", "suite/bin/" + name, name)
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
