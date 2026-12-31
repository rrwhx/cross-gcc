import artifacts


def recipe(PackageDef):
    return PackageDef(
        name="git", version="2.51.3", description="精简版 Git（本地内建命令）",
        git_url="https://github.com/git/git.git",
        git_ref="56332d1945e81bf0745a1e4544f9d23e975bfa93",
        supports_shared=False,
        build_system="custom", custom_builder="build_git", pkg_type="executable",
        dependencies=["zlib"], install_files={"git": "/usr/bin/git"},
    )


def build(engine, pkg, src, work, dest, result):
    def run(*cmd):
        engine.run(list(cmd), cwd=work, env=engine.env).check_returncode()

    if not engine.install:
        raise ValueError("Git 需要安装 zlib 后才能链接")
    run("cp", "-R", src, "suite")
    run("make", "-C", "suite", f"-j{engine.jobs}", "git", "CC=" + engine.env["CC"],
        "AR=" + engine.env.get("AR", "ar"), "ZLIB_PATH=" + str(dest / "usr"),
        "prefix=/usr", "LDFLAGS=-static", "NO_CURL=1", "NO_EXPAT=1", "NO_GETTEXT=1",
        "NO_PERL=1", "NO_PYTHON=1", "NO_TCLTK=1", "NO_OPENSSL=1", "NO_ICONV=1",
        "NO_REGEX=1", "NO_LIBPCRE=1")
    run("cp", "suite/git", "git")
    if engine.install:
        artifacts.install_declared(engine, pkg, work, dest)
