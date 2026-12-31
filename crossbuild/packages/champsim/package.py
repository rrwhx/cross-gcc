import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="champsim",
        version="master",
        description="ChampSim 缓存模拟器",
        git_url="https://github.com/ChampSim/ChampSim.git",
        git_recursive=True,
        build_system="custom",
        custom_builder="build_champsim",
        copy_source=True,
        install_files={"bin/champsim": "/usr/bin/champsim"},
        note="构建阶段运行宿主 vcpkg，预取仅准备带子模块的源码",
        supports_static=False,
        supports_shared=True,
        pkg_type="framework",
    )


def build(engine, pkg, src_path, build_dir, inst_dir, result):
    """ChampSim: vcpkg + config.sh + make"""
    # 初始化 vcpkg
    vcpkg_sh = src_path / "vcpkg" / "bootstrap-vcpkg.sh"
    if vcpkg_sh.exists():
        r = engine.run(["bash", str(vcpkg_sh)], cwd=src_path)
        if r.returncode != 0:
            raise RuntimeError("vcpkg bootstrap 失败")
        r = engine.run([str(src_path / "vcpkg" / "vcpkg"), "install"], cwd=src_path)
        if r.returncode != 0:
            raise RuntimeError("vcpkg install 失败")

    # 配置
    config_json = src_path / "champsim_config.json"
    if not config_json.exists():
        config_json = src_path / "config.json"
    if config_json.exists():
        r = engine.run(["./config.sh", str(config_json)], cwd=src_path, env=engine.env,
                       log_file=engine.log_dir / f"{pkg.name}_config.log")
        if r.returncode != 0:
            raise RuntimeError("ChampSim config.sh 失败")

    make_cmd = ["make", f"-j{engine.jobs}"]
    r = engine.run(make_cmd, cwd=src_path, env=engine.env,
                   log_file=engine.log_dir / f"{pkg.name}_build.log")
    if r.returncode != 0:
        raise RuntimeError("ChampSim make 失败")
    if engine.install:
        artifacts.install_declared(engine, pkg, src_path, inst_dir)
