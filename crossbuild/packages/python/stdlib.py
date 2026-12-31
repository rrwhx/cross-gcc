"""用宿主 Python 打包目标标准库，不运行目标解释器。"""
from pathlib import Path
import shutil
import sys
from zipfile import ZipFile

src, build, root = map(Path, sys.argv[1:4])
version = sys.argv[4]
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

# 复用随附 pip 中的 certifi，目标机无需先安装 pip。
certs = root / "share/ca-certificates"
certs.mkdir(parents=True)
pip_wheel, = (stdlib / "ensurepip/_bundled").glob("pip-*.whl")
with ZipFile(pip_wheel) as wheel:
    (certs / "cacert.pem").write_bytes(wheel.read("pip/_vendor/certifi/cacert.pem"))
    (certs / "certifi-LICENSE").write_bytes(wheel.read("pip/_vendor/certifi/LICENSE"))
shutil.copy2(Path(__file__).with_name("sitecustomize.py"), stdlib)

# 保留 tzdata 的包结构和许可证，zoneinfo 在系统缺少时区时自动回退。
with ZipFile(sys.argv[5]) as wheel:
    wheel.extractall(stdlib)

generated = build / (build / "pybuilddir.txt").read_text().strip()
for path in generated.glob("_sysconfig*"):
    if path.suffix in (".py", ".json"):
        shutil.copy2(path, stdlib)
