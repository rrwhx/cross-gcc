"""打包目标解释器和 glibc，仅使用交叉编译器与 readelf。"""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

# 旧版 manylinux 扩展可能依赖 glibc 已合并的兼容库，部分新架构没有这些库。
COMPAT_LIBS = ("libpthread.so.0", "libdl.so.2", "librt.so.1", "libutil.so.1", "libresolv.so.2")


def package(root, reader, strip):
    cc = os.environ["CC"]
    env = dict(os.environ, LC_ALL="C")
    entry = root / "bin/python3"
    runtime = root / "lib/python-runtime"
    runtime.mkdir()
    python = runtime / "python3"
    entry.rename(python)

    def readelf(path):
        return subprocess.check_output([reader, "-W", "-l", "-d", path], env=env, text=True)

    match = re.search(r"Requesting program interpreter: (.*)\]", readelf(python))
    if not match or not Path(match[1]).name.startswith("ld-linux"):
        sys.exit("自包含动态 Python 需要 Linux glibc 工具链")
    loader = Path(match[1]).name

    # 交叉工具链的库目录并不总与目标机路径相同，按实际编译器的搜索顺序查找。
    for name in (loader, "libc.so.6", "libm.so.6", "libgcc_s.so.1", *COMPAT_LIBS):
        lib = Path(subprocess.check_output([cc, f"-print-file-name={name}"], text=True).strip())
        if lib.is_absolute() and lib.is_file():
            shutil.copy2(lib, runtime / name)
        elif name not in COMPAT_LIBS:
            sys.exit(f"目标工具链中缺少 {name}")
    if b"--argv0" not in (runtime / loader).read_bytes():
        sys.exit("目标 glibc 加载器需要支持 --argv0（glibc 2.33+）")
    for path in runtime.iterdir():
        for name in re.findall(r"\(NEEDED\).*?\[(.*?)\]", readelf(path)):
            if not (runtime / name).is_file():
                sys.exit(f"{path.name} 需要未打包的动态库: {name}")
    if strip:
        subprocess.run([os.environ.get("STRIP", "strip"), "--strip-unneeded", *runtime.iterdir()], check=True)
    subprocess.run([cc, "-Os", "-static", f'-DLOADER_NAME="{loader}"',
                    Path(__file__).with_name("launcher.c"), "-o", entry], check=True)


if __name__ == "__main__":
    package(Path(sys.argv[1]), sys.argv[2], "--strip" in sys.argv[3:])
