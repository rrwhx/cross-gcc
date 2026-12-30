def recipe(PackageDef):
    return PackageDef(
        name="jsc",
        version="main",
        description="JavaScriptCore (WebKit JSCOnly 端口)",
        git_url="https://github.com/WebKit/WebKit.git",
        build_system="script",
        pkg_type="framework",
        # WebKit 不走 configure/cmake 直调, 而是由自带脚本代理整个流程
        build_script=["Tools/Scripts/build-jsc", "--jsc-only",
                      "--build-dir=build_static"],
        static_args=["--cmakeargs=-DENABLE_STATIC_JSC=ON"],
        supports_shared=False,
        static_link_exe=False,  # 链接由 build-jsc/cmake 接管
        # build-jsc 无 install 目标, 产物靠声明式挑出
        has_install_target=False,
        install_files={"build_static/bin/jsc": "/usr/bin/jsc"},
    )
