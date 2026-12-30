"""目标配置和 Linux ELF 校验。"""
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
ARCH = {"riscv64": (64, "RISC-V"), "riscv32": (32, "RISC-V"),
        "aarch64": (64, "AArch64"), "loongarch64": (64, "LoongArch"),
        "x86_64": (64, "Advanced Micro Devices X86-64"), "i686": (32, "Intel 80386"),
        "i386": (32, "Intel 80386"), "arm": (32, "ARM"),
        "mipsel": (32, "MIPS R3000"), "mips": (32, "MIPS R3000")}


def config(kind, name, keys):
    if not name:
        return {}
    if not re.fullmatch(r"[\w.-]+", name):
        raise ValueError(f"配置名无效: {name}")
    data = json.loads((ROOT / "configs" / kind / f"{name}.json").read_text())
    if not isinstance(data, dict) or data.keys() - set(keys):
        raise ValueError(f"无效配置: {name}")
    for k, v in data.items():
        if not isinstance(v, bool if k == "debug" else str):
            raise ValueError(f"字段类型错误: {k}")
    return data


def probe_riscv(env, target):
    text = subprocess.check_output([env["CC"], "-dM", "-E", "-x", "c", os.devnull],
                                   env=env, text=True)
    macros = dict(re.findall(r"^#define (\w+)[ \t]+(.*)$", text, re.M))
    width = macros.get("__riscv_xlen")
    if width not in ("32", "64") or target.split("-")[0] != "riscv" + width:
        raise ValueError(f"编译器 __riscv_xlen={width} 与 {target} 不符")
    return {"xlen": int(width), "vector": "__riscv_vector" in macros}


def preset_path(config, key, quiet=False):
    """只在主目录缺失时使用显式配置的旧安装，避免掩盖安装不完整的问题。"""
    path = config[key]
    fallback = config.get("fallback_" + key)
    if fallback and not (ROOT.parent / path).exists() and (ROOT.parent / fallback).is_dir():
        if not quiet:
            print(f"[WARN] 未找到 {path}，使用旧工具链目录 {ROOT.parent / fallback}", file=sys.stderr)
        return fallback
    return path


def resolve(a):
    t = config("toolchains", a.toolchain, ("target", "root", "llvm", "fallback_root", "fallback_llvm"))
    p = config("profiles", a.profile, ("march", "mabi", "optimization", "debug", "linkage"))
    if a.native and (a.target or t or a.toolchain_dir):
        raise ValueError("--native 与交叉工具链冲突")
    a.llvm = None
    if a.toolchain:
        if a.toolchain_dir or a.cc or a.cxx or (a.target and a.target != t["target"]):
            raise ValueError("命名工具链与手动参数冲突")
        a.target = t["target"]
        quiet = a.list or a.fetch
        a.toolchain_dir = str((ROOT.parent / preset_path(t, "root", quiet)).resolve())
        if "llvm" in t:
            a.llvm = preset_path(t, "llvm", quiet)
    if not a.native and not a.target:
        raise ValueError("缺少目标三元组")
    if a.target and not re.fullmatch(r"[a-zA-Z0-9][\w.+-]*", a.target):
        raise ValueError("目标三元组无效")
    if "linkage" in p and p["linkage"] not in ("static", "shared"):
        raise ValueError("linkage 必须为 static 或 shared")
    a.linkage = a.linkage or p.get("linkage")
    a.march = a.march or p.get("march")
    a.mabi = a.mabi or p.get("mabi")
    a.flags = []
    for key in ("march", "mabi"):
        v = getattr(a, key)
        if v:
            if not re.fullmatch(r"[\w.+-]+", v):
                raise ValueError(f"{key} 无效")
            a.flags.append(f"-{key}={v}")
    if "optimization" in p:
        if not re.fullmatch(r"O[0123sgz]", p["optimization"]):
            raise ValueError("优化等级无效")
        a.flags.append("-" + p["optimization"])
    if "debug" in p:
        a.flags.append("-g" if p["debug"] else "-g0")
    if a.march and a.march.startswith("rv") and not a.target.startswith("riscv"):
        raise ValueError("RISC-V ISA 和目标架构不匹配")


def set_build_paths(a, linkage):
    # 单一链接方式沿用已有目录，混合构建使用独立工作目录。
    identity = [a.target, a.toolchain_dir, a.llvm, a.cc, a.cxx, a.flags, linkage != "shared", a.strip]
    digest = hashlib.sha256(json.dumps(identity).encode()).hexdigest()[:10]
    label = f"{a.toolchain or a.target or 'native'}-{a.profile or 'default'}"
    a.variant = f"{label}-{linkage}-{digest}"
    if not a.work_dir:
        a.work_dir = str(ROOT / "out" / a.variant)
    if not a.install_dir:
        a.install_dir = str(Path(a.work_dir) / "install")


def inspect_elf(path, target, static, abi=None, reader="readelf", march=None, *, vector=None, probe=None, probing=False, recorder=None):
    command = [reader, "-W", "-h", "-l", "-d", "-A", str(path)]
    if recorder:
        recorder.verify(command, static)
    text = subprocess.check_output(command,
                                   env=dict(os.environ, LC_ALL="C"), text=True)
    def field(key):
        match = re.search(r"^\s*" + key + r":\s*(.+)$", text, re.M)
        return match[1].strip() if match else ""
    if not re.match(r"^(EXEC|DYN)\b", field("Type")):
        raise ValueError(f"{path}: 不支持的 ELF 类型 {field('Type')}")
    machine = field("Machine")
    cpu = target.split("-")[0]
    arch = ARCH.get(cpu)
    identity = dict(machine=machine, elf_class=field("Class"), data=field("Data"))
    if not all(identity.values()):
        raise ValueError(f"{path}: ELF 头信息不完整")
    if probe is not None and any(probe[k] != v for k, v in identity.items()):
        raise ValueError(f"{path}: ELF 架构、位宽或字节序与编译器探测结果不符")
    if target and not arch and probe is None and not probing:
        raise ValueError(f"{path}: 未知目标 {target}，需要编译器探测结果")
    if cpu in ("mips", "mipsel") and ("little endian" in identity["data"]) != (cpu == "mipsel"):
        raise ValueError(f"{path}: ELF 字节序与 {target} 不符")
    if arch and (machine != arch[1] or field("Class") != f"ELF{arch[0]}"):
        raise ValueError(f"{path}: ELF 架构错误 {machine}，预期 {target}")
    if abi and machine == "RISC-V":
        fp = int(field("Flags").split(",")[0], 16) & 6
        if fp != {"d": 4, "f": 2}.get(abi[-1], 0):
            raise ValueError(f"{path}: 浮点 ABI 与 {abi} 不符")
    isa = field("Tag_RISCV_arch")
    if march and vector is False and re.search(r"_v[0-9]", isa):
        raise ValueError(f"{path}: {march} 产物意外包含 RVV")
    needed = re.findall(r"\(NEEDED\).*?\[(.*?)\]", text)
    dynamic = bool(needed or re.search(r"^\s*INTERP\s|\(NEEDED\)", text, re.M))
    if static and dynamic:
        raise ValueError(f"{path}: 要求完全静态链接，检测到 INTERP 或 NEEDED")
    return dict(**identity, flags=field("Flags"),
                isa=isa, dynamic=dynamic, needed=needed)


def prepare(engine):
    a, env = engine.args, engine.env
    flags = list(a.flags)
    if a.toolchain_dir and not (Path(a.toolchain_dir) / "bin" / (a.target + "-gcc")).is_file() and not a.cc:
        raise ValueError(f"工具链目录缺少 {a.target}-gcc: {a.toolchain_dir}")
    if a.llvm:
        bindir = ROOT.parent / a.llvm / "bin"
        env.update(CC=str(bindir / "clang"), CXX=str(bindir / "clang++"))
        flags += ["--target=" + a.target, "--sysroot=" + str(engine.sysroot),
                  "--gcc-toolchain=" + a.toolchain_dir, "-fuse-ld=lld"]
    for key in ("CC", "CXX"):
        compiler = shutil.which(env[key], path=env["PATH"])
        if not compiler:
            if key == "CXX":
                continue
            raise ValueError(f"找不到编译器 {env[key]}")
        if flags:
            script = "#!/bin/sh\nexec " + shlex.quote(compiler) + ' "$@" ' + shlex.join(flags) + "\n"
            digest = hashlib.sha256(script.encode()).hexdigest()[:16]
            wrapper = engine.build_base / ".compilers" / digest / key.lower()
            wrapper.parent.mkdir(parents=True, exist_ok=True)
            if not wrapper.exists() or wrapper.read_text() != script:
                wrapper.write_text(script)
            wrapper.chmod(0o755)
            env[key] = str(wrapper)
    engine.options = dict(variant=a.variant, flags=flags, toolchain=a.toolchain,
                          profile=a.profile, toolchain_dir=a.toolchain_dir,
                          compiler=subprocess.check_output([env["CC"], "--version"], env=env,
                                                           text=True).splitlines()[0])
    if a.target and not a.llvm:
        triple = subprocess.check_output([env["CC"], "-dumpmachine"], env=env, text=True).strip()
        engine.options["compiler_target"] = triple
        if triple.split("-")[0] != a.target.split("-")[0] or ("musl" in triple) != ("musl" in a.target):
            raise ValueError(f"编译器目标 {triple} 与 {a.target} 不符")
        if not engine.sysroot:
            root = subprocess.check_output([env["CC"], "-print-sysroot"], env=env, text=True).strip()
            if root and root != "/":
                engine.sysroot = Path(root)
    a.riscv_vector = None
    if a.target.startswith("riscv"):
        engine.options["riscv"] = probe_riscv(env, a.target)
        a.riscv_vector = engine.options["riscv"]["vector"]
    if "linux" not in a.target and not (a.native and os.uname().sysname == "Linux"):
        return
    engine.reader = shutil.which(a.target + "-readelf", path=env["PATH"]) or "readelf"
    with tempfile.TemporaryDirectory(dir=engine.build_base) as tmp:
        out = Path(tmp) / "probe"
        cmd = [env["CC"], "-x", "c", "-", "-o", str(out)]
        if a.linkage == "static":
            cmd.append("-static")
        subprocess.run(cmd, input="int main(void){return 0;}\n", text=True, env=env, check=True)
        engine.options["probe"] = inspect_elf(out, a.target, a.linkage == "static", a.mabi, engine.reader, a.march,
                                              vector=a.riscv_vector, probing=True)
