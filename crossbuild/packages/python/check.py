"""在临时目录或 QEMU User 中验证交付包，不访问网络。"""
import asyncio
import bz2
import ctypes
import decimal
import gzip
import json
import lzma
from pathlib import Path
import sqlite3
import ssl
import sys
import sysconfig
import zlib
from compression import zstd

required = {"_ssl", "_hashlib", "_ctypes", "_decimal", "_sqlite3", "zlib", "_bz2", "_lzma", "_zstd"}
missing = required.difference(sys.builtin_module_names)
if missing:
    sys.exit(f"缺少内建模块: {sorted(missing)}")
if Path(sys.executable).resolve().parents[1] != Path(sys.prefix).resolve():
    sys.exit(f"标准库路径未正确重定位: {sys.prefix}")

include = Path(sysconfig.get_path("include"))
if include != Path(sysconfig.get_config_var("INCLUDEPY")) or not (include / "Python.h").is_file():
    sys.exit(f"Python 开发头文件缺失或未正确重定位: {include}")
if not Path(sysconfig.get_config_h_filename()).is_file() or not Path(sysconfig.get_makefile_filename()).is_file():
    sys.exit("缺少目标 Python 的 pyconfig.h 或 Makefile")

data = bytes(range(256)) * 32
for codec in (zlib, gzip, bz2, lzma, zstd):
    if codec.decompress(codec.compress(data)) != data:
        sys.exit(f"压缩往返失败: {codec.__name__}")
with sqlite3.connect(":memory:") as db:
    assert db.execute("select 6*7").fetchone() == (42,)
assert ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT).get_ciphers()
assert ctypes.sizeof(ctypes.c_void_p) == (sys.maxsize.bit_length() + 1) // 8
assert decimal.Decimal("0.1") + decimal.Decimal("0.2") == decimal.Decimal("0.3")
assert asyncio.run(asyncio.sleep(0, result=json.loads('{"answer":42}')["answer"])) == 42
assert not any(str(getattr(m, "__file__", "")).endswith(".so") for m in sys.modules.values())
print(sys.version, sysconfig.get_config_var("MULTIARCH"), ssl.OPENSSL_VERSION, sqlite3.sqlite_version)
if (Path(sys.prefix) / "lib/python-runtime/python3").is_file():
    # 扩展需要通过动态符号表访问 Python C API。
    assert ctypes.c_void_p.in_dll(ctypes.pythonapi, "PyExc_RuntimeError").value == id(RuntimeError)
    print("动态版 Python C API 导出正常")
print(f"运行测试通过，共 {len(sys.builtin_module_names)} 个内建模块")
