"""用宿主 Python 打包目标标准库，不运行目标解释器。"""
from pathlib import Path
import shutil
import sys
import zipfile

src, build, root = map(Path, sys.argv[1:4])
version = sys.argv[4]
(root / "bin").mkdir(exist_ok=True)
shutil.copy2(build / "python", root / "bin/python3")
(root / "lib" / f"python{version}" / "lib-dynload").mkdir(parents=True, exist_ok=True)

stdlib = src / "Lib"
exclude = {"__pycache__", "test", "tests", "idlelib", "ensurepip", "tkinter", "turtledemo"}
generated = build / (build / "pybuilddir.txt").read_text().strip()
with zipfile.ZipFile(root / "lib" / f"python{version.replace('.', '')}.zip", "w", zipfile.ZIP_DEFLATED) as bundle:
    for path in sorted(stdlib.rglob("*")):
        rel = path.relative_to(stdlib)
        if not exclude.intersection(rel.parts) and path.suffix in (".py", ".txt", ".json", ".dat") and path.is_file():
            bundle.write(path, str(rel))
    for path in sorted(generated.glob("_sysconfig*")):
        if path.suffix in (".py", ".json"):
            bundle.write(path, path.name)
