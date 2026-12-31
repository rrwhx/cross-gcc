"""用宿主 Python 打包目标标准库，不运行目标解释器。"""
from pathlib import Path
import shutil
import sys
from zipfile import ZipFile


def copy_sysconfig(build, stdlib):
    # 目标 ABI 的名称由 CPython 决定，例如 i686 工具链可生成 i386 的配置。
    generated = build / (build / "pybuilddir.txt").read_text().strip()
    configs = list(generated.glob("_sysconfigdata*.py"))
    if len(configs) != 1:
        sys.exit(f"应有一份目标 Python 的 sysconfig 配置，实际找到 {len(configs)} 份: {generated}")
    shutil.copy2(configs[0], stdlib)
    for path in generated.glob("_sysconfig_vars*.json"):
        shutil.copy2(path, stdlib)


def copy_certificates(stdlib, certs):
    # 复用随附 pip 中的 certifi，目标机无需先安装 pip。
    wheels = list((stdlib / "ensurepip/_bundled").glob("pip-*.whl"))
    if len(wheels) != 1:
        sys.exit(f"ensurepip 应自带一个 pip wheel，实际找到 {len(wheels)} 个")
    certs.mkdir(parents=True)
    with ZipFile(wheels[0]) as wheel:
        (certs / "cacert.pem").write_bytes(wheel.read("pip/_vendor/certifi/cacert.pem"))
        (certs / "certifi-LICENSE").write_bytes(wheel.read("pip/_vendor/certifi/LICENSE"))
    shutil.copy2(Path(__file__).with_name("sitecustomize.py"), stdlib)


def package(src, build, root, version, tzdata):
    (root / "bin").mkdir(exist_ok=True)
    shutil.copy2(build / "python", root / "bin/python3")

    # 按目录保留包数据，包括 ensurepip 自带的 wheel 和 venv 的激活脚本。
    stdlib = root / "lib" / f"python{version}"
    ignore = shutil.ignore_patterns("__pycache__", "*.pyc", "*.pyo", "test", "tests",
                                    "idlelib", "tkinter", "turtledemo", "site-packages")
    shutil.copytree(src / "Lib", stdlib, ignore=ignore)
    (stdlib / "site-packages").mkdir()
    # 即使扩展已全部内建，CPython 仍通过此目录定位 exec_prefix。
    (stdlib / "lib-dynload").mkdir()

    copy_sysconfig(build, stdlib)
    copy_certificates(stdlib, root / "share/ca-certificates")
    # 保留 tzdata 的包结构和许可证，zoneinfo 在系统缺少时区时自动回退。
    with ZipFile(tzdata) as wheel:
        wheel.extractall(stdlib)


if __name__ == "__main__":
    package(Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4], Path(sys.argv[5]))
