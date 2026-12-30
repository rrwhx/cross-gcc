import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="memtester",
        version="4.7.1",
        description="内存读写校验",
        archive_ext="tar.gz",
        pkg_type="executable",
        build_system="custom",
        custom_builder="build_memtester",
        install_files={"memtester": "/usr/bin/memtester"},
        supports_shared=False,
        release_default=True,
    )


def build(engine, pkg, src_path, build_dir, inst_dir, result):
    # 上游从 conf-cc 和 conf-ld 读取命令，安装目标不支持 DESTDIR。
    # 沿用上游编译选项，直接在独立构建目录生成目标程序。
    cmd = [engine.env["CC"], "-O2", "-DPOSIX", "-D_POSIX_C_SOURCE=200809L",
           "-D_FILE_OFFSET_BITS=64", "-DTEST_NARROW_WRITES", "-static",
           str(src_path / "memtester.c"), str(src_path / "tests.c"), "-o", "memtester"]
    r = engine.run(cmd, cwd=build_dir, env=engine.env, log_file=engine.log_dir / "memtester_build.log")
    if r.returncode != 0:
        raise RuntimeError("memtester 编译失败")
    if engine.install:
        artifacts.install_declared(engine, pkg, build_dir, inst_dir)
