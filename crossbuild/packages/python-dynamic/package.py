"""依赖库沿用默认静态配方，仅 Python 主程序动态链接随包的 glibc。"""
from dataclasses import replace

from packages.python.package import build, recipe as python_recipe, source


def recipe(PackageDef):
    return replace(python_recipe(PackageDef), name="python-dynamic",
                   description="支持原生扩展的 CPython，随包提供 glibc 和加载器",
                   custom_builder="build_python_dynamic", supports_static=False, supports_shared=True)
