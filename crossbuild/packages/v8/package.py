"""为 Linux riscv64、AArch64 和 x86-64 构建 d8，宿主工具不继承交叉编译环境。"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sources
import toolchain

HERE = Path(__file__).resolve().parent
PATCH = HERE / "v8-static.patch"
DEPOT = "f16280dcfa3b87960a46ddd57f019f0f6a66c683"
TOOLS_URL = "https://chromium.googlesource.com/chromium/tools/depot_tools.git"


def recipe(PackageDef):
    return PackageDef(name="v8", version="16.2.0", pkg_type="executable", program="d8",
                      install_files={name: "/usr/bin/" + name for name in
                                     ("d8", "snapshot_blob.bin", "icudtl.dat")},
                      git_url="https://chromium.googlesource.com/v8/v8.git",
                      git_ref="cd8e6b4aaf8c25483dcc0e1163062c6e538f6d2e",
                      build_system="custom", custom_builder="build_v8",
                      supports_shared=False, version_locked=True, linux_only=True, glibc_only=True,
                      arches=tuple(t.split("-")[0] for t in TARGETS), job_memory_mb=2048,
                      note="单独构建；预取同步 gclient，构建阶段还会安装 Chromium sysroot",
                      description="静态 Linux d8（RISC-V / AArch64 / x86-64）")


def host_env(root):
    env = os.environ.copy()
    for key in ("CC", "CXX", "CFLAGS", "CXXFLAGS", "LDFLAGS", "AR", "LD",
                "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(key, None)
    return dict(env, PATH=f"{root}/depot_tools:{env['PATH']}", DEPOT_TOOLS_UPDATE="0")


def preflight(pkg, args):
    if args.target not in TARGETS:
        raise ValueError(f"V8 不支持 {args.target}，支持 {', '.join(TARGETS)}")


def source(engine, pkg):
    override = engine.args.sources.get(pkg.name)
    existing = override.location if override else None
    src = Path(existing).resolve() if existing else engine.src_dir / "v8"
    root = src.parent
    tools = root / "depot_tools"
    env = host_env(root)

    def git(repo, *args):
        return subprocess.check_output(["git", "-C", repo, *args], env=env).strip()

    def check(repo, url, commit):
        if (git(repo, "remote", "get-url", "origin").decode() != url or
                git(repo, "rev-parse", "HEAD").decode() != commit):
            raise ValueError(f"{repo} 的 origin 或提交与配方不符")

    if not existing and not tools.exists():
        lib = HERE.parents[2] / "lib.sh"
        subprocess.run(["bash", "-c", 'set -eu; source "$1"; git_clone "$2" "$3" 1 "$4"',
                            "depot", lib, TOOLS_URL, tools, DEPOT], env=env, check=True)
    check(tools, TOOLS_URL, DEPOT)
    if git(tools, "status", "--porcelain", "--untracked-files=no"):
        raise ValueError("depot_tools 有已跟踪的修改，请检查工作树")
    stamp = root / ".v8-synced"
    state = json.dumps(dict(v8=pkg.git_ref, depot_tools=DEPOT,
                            patch=hashlib.sha256(PATCH.read_bytes()).hexdigest()), sort_keys=True)
    if not existing and stamp.exists() and stamp.read_text().strip() not in (state, pkg.git_ref):
        raise ValueError(f"同步记录不匹配，请检查 V8 缓存: {root}")
    if not existing and not stamp.exists():
        subprocess.run([tools / "ensure_bootstrap"], env=env, cwd=root, check=True)
        if not (root / ".gclient").exists():
            subprocess.run(["gclient", "config", "--name=v8", pkg.git_url], cwd=root, env=env, check=True)
        if (src / ".git").exists():
            check(src, pkg.git_url, pkg.git_ref)
            if git(src, "status", "--porcelain"):
                raise ValueError("V8 已修改，无法自动重试同步")
        subprocess.run(["gclient", "sync", "--no-history", "--revision", f"v8@{pkg.git_ref}"],
                       env=env, cwd=root, check=True)
    check(src, pkg.git_url, pkg.git_ref)
    if git(src, "ls-files", "--others", "--exclude-standard"):
        raise ValueError("V8 存在未跟踪文件，请检查工作树")
    # 比较补丁涉及的实际改动，避免 Git 的对象缩写长度影响判断。
    def changes(data):
        return [line.rstrip() for line in data.splitlines() if not line.startswith(b"index ")]
    diff = git(src, "diff", "--no-color", "--no-ext-diff", "HEAD")
    if not diff and not existing:
        subprocess.run(["git", "apply", PATCH], cwd=src, check=True, env=env)
    elif changes(diff) != changes(PATCH.read_bytes().strip()):
        raise ValueError("V8 工作树与配方补丁不匹配，未覆盖本地修改")
    # 老版本只保存 V8 提交；校验实际工作树通过后再升级记录。
    if not existing and (not stamp.exists() or stamp.read_text().strip() != state):
        tmp = root / ".v8-synced.tmp"
        tmp.write_text(state)
        tmp.replace(stamp)
    return src, ""


# GN CPU、Chromium sysroot 架构、独立构建目录。
TARGETS = {
    "x86_64-linux-gnu": ("x64", "amd64", "x64-static"),
    "aarch64-linux-gnu": ("arm64", "arm64", "arm64-static"),
    "riscv64-linux-gnu": ("riscv64", "riscv64", "rv64-static"),
}


def runtime_gcc(target, env, provider):
    if provider:
        return provider
    # 优先使用发行版提供的配套静态库。GCC 仅用于定位运行库。
    gcc = shutil.which(target + "-gcc", path=os.defpath) or shutil.which(target + "-gcc", path=env["PATH"])
    if not gcc and target == os.uname().machine + "-linux-gnu":
        gcc = shutil.which("gcc", path=env["PATH"])
    if not gcc:
        raise ValueError(f"找不到 {target}-gcc，无法定位目标静态运行库")

    return gcc


def gn_args(target, env, gcc):
    cpu = TARGETS[target][0]
    template = (HERE / "args.gn.in").read_text()

    def library_dir(name):
        path = subprocess.check_output([gcc, "-print-file-name=" + name], env=env, text=True).strip()
        if not Path(path).is_absolute() or not Path(path).is_file():
            raise ValueError(f"{gcc} 找不到静态库 {name}")
        return str(Path(path).resolve().parent)

    gcc_dir = library_dir("libgcc.a")
    lib_dir = library_dir("libc.a")
    for file in (Path(gcc_dir) / "libgcc_eh.a", Path(lib_dir) / "crt1.o"):
        if not file.is_file():
            raise ValueError(f"缺少 {target} 静态链接文件: {file}")
    symbols = env.get("V8_SYMBOL_LEVEL", "2")
    if symbols not in ("0", "1", "2"):
        raise ValueError("V8_SYMBOL_LEVEL 必须为 0、1 或 2")
    args = template.format(cpu=cpu, symbols=symbols, gcc_dir=json.dumps(gcc_dir), lib_dir=json.dumps(lib_dir))
    return args, gcc_dir, lib_dir


def build(engine, pkg, src, work, dest, result):
    env = host_env(src.parent)
    root = engine.args.toolchain_dir
    provider = str(Path(root).resolve() / "bin" / (engine.target + "-gcc")) if root else None
    gcc = runtime_gcc(engine.target, env, provider)
    actual = subprocess.check_output([gcc, "-dumpmachine"], env=env, text=True).strip()
    if actual != engine.target:
        raise ValueError(f"静态运行库目标 {actual} 与 {engine.target} 不符")
    version = subprocess.check_output([gcc, "-dumpfullversion"], env=env, text=True).strip()
    args, gcc_dir, lib_dir = gn_args(engine.target, env, gcc)
    (src / "out").mkdir(exist_ok=True)
    _, arch, name = TARGETS[engine.target]
    if provider or env.get("V8_SYMBOL_LEVEL", "2") != "2":
        name += "-" + sources.key(args, version)
    roots = json.loads((src / "build/linux/sysroot_scripts/sysroots.json").read_text())
    sysroot = next(v["SysrootDir"] for k, v in roots.items() if k.endswith("_" + arch))
    out = sources.build_area(src / "out", name, pkg.git_ref, engine.args.rebuild, default=name)
    relative = str(out.relative_to(src))
    out.mkdir(parents=True, exist_ok=True)
    config = out / "args.gn"
    if config.exists() and config.read_text() != args:
        raise ValueError(f"已有配置不匹配: {config}")
    if not config.exists():
        config.write_text(args)
    llvm = src / "third_party/llvm-build/Release+Asserts/bin"
    engine.reader = str(llvm / "llvm-readelf")
    engine.env["STRIP"] = str(llvm / "llvm-strip")
    engine.recorder.note(f"[编译器] {llvm / 'clang++'} + LLD")
    engine.recorder.note(f"[静态运行库] {gcc} (GCC {version}) {gcc_dir} {lib_dir}")
    result.inputs.update(runtime_gcc=gcc, runtime_gcc_version=version, runtime_lib_dir=lib_dir,
                         runtime_gcc_dir=gcc_dir, cc=str(llvm / "clang"), cxx=str(llvm / "clang++"),
                         compiler=subprocess.check_output([llvm / "clang", "--version"], text=True).splitlines()[0],
                         sysroot=str(src / "build/linux" / sysroot),
                         depot_tools=DEPOT, gn=args, patch_sha256=hashlib.sha256(PATCH.read_bytes()).hexdigest())
    result.build_dir = str(out)
    engine.recorder.gn(out, relative, args)
    for stage, cmd in [
        ("sysroot", ["python3", "build/linux/sysroot_scripts/install-sysroot.py", f"--arch={arch}"]),
        ("configure", ["buildtools/linux64/gn", "gen", relative, "--fail-on-unused-args"]),
        ("build", ["third_party/ninja/ninja", "-C", relative, "-j", str(engine.jobs), "d8"]),
    ]:
        engine.run(cmd, cwd=src, env=env, log_file=engine.log_dir / f"v8_{stage}.log").check_returncode()
        if stage == "sysroot":
            # 使用实际 Clang、Chromium 头文件和目标静态库试链接，提前发现不兼容组合。
            probe = work / "probe"
            subprocess.run([llvm / "clang++", "--target=" + engine.target,
                            "--sysroot=" + result.inputs["sysroot"], "-fuse-ld=lld", "-static",
                            "--gcc-install-dir=" + gcc_dir, "-B" + lib_dir, "-L" + lib_dir,
                            "-nostdlib++", "-x", "c++", "-", "-o", probe, "-ldl", "-lpthread", "-lrt"],
                           input="#include <stdio.h>\nint main() { return puts(\"ok\") < 0; }\n",
                           env=env, text=True, check=True)
            toolchain.inspect_elf(probe, engine.target, True, reader=engine.reader)
    bindir = dest / "usr/bin" if engine.install else work
    bindir.mkdir(parents=True, exist_ok=True)
    engine.recorder.command(["mkdir", "-p", bindir], env=env)
    for file in pkg.install_files:
        engine.recorder.command(["cp", out / file, bindir / file], env=env)
        shutil.copy(out / file, bindir / file)
