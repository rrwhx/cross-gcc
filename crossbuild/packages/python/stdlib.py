"""从 CPython 的临时安装树整理可搬迁的运行包，不执行目标解释器。"""
from pathlib import Path
import re
import shutil
import sys
from zipfile import ZipFile


def relocate_sysconfig(stdlib, makefile, src, prefix, work):
    # 扩展构建不能沿用交叉构建时的临时头文件、库目录和解释器路径。
    data, = stdlib.glob("_sysconfigdata*.py")
    for path in (data, makefile, *stdlib.glob("_sysconfig_vars*.json")):
        text = path.read_text()
        text = re.sub(rf"(?:-static )?-[IL]{re.escape(str(prefix))}/[\w./+-]+", "", text)
        text = text.replace(str(prefix), "/usr").replace(str(src), ".")
        text = text.replace(str(work / "host/python"), "python3").replace(str(work / "target"), ".")
        text = text.replace(str(Path.home() / ".local"), "~/.local")
        path.write_text(text)

    # sysconfig.get_path() 已按运行目录解析，直接读取配置变量时也使用基础解释器的路径。
    with data.open("a") as stream:
        stream.write("""
import sys
for key in ("BINDIR", "BINLIBDEST", "CONFINCLUDEDIR", "CONFINCLUDEPY", "DESTLIB",
            "DESTSHARED", "INCLUDEDIR", "INCLUDEPY", "LIBDEST", "LIBDIR", "LIBPL"):
    if build_time_vars.get(key, "").startswith("/usr/"):
        build_time_vars[key] = sys.base_prefix + build_time_vars[key][4:]
build_time_vars["EXENAME"] = sys.base_prefix + "/bin/python3"
""")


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


def package(src, prefix, work, version, tzdata):
    installed = work / "stage/usr"
    # 上游的两个无版本入口是符号链接。复制实际文件，动态版随后会替换 python3。
    (work / "bin").mkdir()
    for name in ("python3", "python3-config"):
        shutil.copy2(installed / "bin" / name, work / "bin" / name)
    # LIBPL 会调用 relocate；LIBDEST 提前展开真实前缀会让 /usr 被替换两次。
    config = work / "bin/python3-config"
    config.write_text(config.read_text().replace("LIBDEST=${prefix_real}/", "LIBDEST=${prefix}/"))

    minor = f"python{version}"
    shutil.copytree(installed / "include" / minor, work / "include" / minor)
    stdlib = work / "lib" / minor
    ignore = shutil.ignore_patterns("__pycache__", "*.pyc", "*.pyo", "test", "tests", "idlelib",
                                    "tkinter", "turtledemo", "config-*", "build-details.json")
    lib = installed / "lib" / minor
    shutil.copytree(lib, stdlib, ignore=ignore)
    # 运行包保留扩展编译需要的 Makefile，跳过嵌入式开发用的静态库和目标文件。
    makefile, = lib.glob("config-*/Makefile")
    config_dir = stdlib / makefile.parent.name
    config_dir.mkdir()
    shutil.copy2(makefile, config_dir)
    # 所有标准扩展内建时，仍需此目录来定位 exec_prefix。
    (stdlib / "lib-dynload").mkdir(exist_ok=True)
    relocate_sysconfig(stdlib, config_dir / "Makefile", src, prefix, work)
    copy_certificates(stdlib, work / "share/ca-certificates")
    with ZipFile(tzdata) as wheel:
        wheel.extractall(stdlib)


if __name__ == "__main__":
    package(Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4], Path(sys.argv[5]))
