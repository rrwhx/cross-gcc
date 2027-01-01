def recipe(PackageDef):
    return PackageDef(
        name="tree-sitter", version="0.28.0", description="增量解析器 C 静态库和头文件",
        git_url="https://github.com/tree-sitter/tree-sitter.git",
        git_ref="0386ef2470de37f3221acaa96e845f1d695c791e",
        supports_shared=False, release_default=True,
        build_system="make", pkg_type="library",
        make_args=["static", "AMALGAMATED=1"], has_install_target=False,
        install_files={"libtree-sitter.a": "/usr/lib/libtree-sitter.a",
                       "lib/include/tree_sitter/api.h": "/usr/include/tree_sitter/api.h"},
    )
