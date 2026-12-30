"""只为 Linux riscv64 构建 d8，宿主工具不继承交叉编译环境。"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sources

HERE = Path(__file__).resolve().parent
PATCH = HERE / "v8-riscv64-static.patch"
DEPOT = "f16280dcfa3b87960a46ddd57f019f0f6a66c683"
TOOLS_URL = "https://chromium.googlesource.com/chromium/tools/depot_tools.git"


def recipe(PackageDef):
    return PackageDef(name="v8", version="16.2.0", pkg_type="executable", program="d8",
                      install_files={name: "/usr/bin/" + name for name in
                                     ("d8", "snapshot_blob.bin", "icudtl.dat")},
                      git_url="https://chromium.googlesource.com/v8/v8.git",
                      git_ref="cd8e6b4aaf8c25483dcc0e1163062c6e538f6d2e",
                      build_system="custom", custom_builder="build_v8",
                      supports_shared=False, description="静态 RISC-V d8")


def host_env(root):
    env = os.environ.copy()
    for key in ("CC", "CXX", "CFLAGS", "CXXFLAGS", "LDFLAGS", "AR", "LD",
                "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(key, None)
    return dict(env, PATH=f"{root}/depot_tools:{env['PATH']}", DEPOT_TOOLS_UPDATE="0")


def source(engine, pkg):
    existing = engine.args.v8_root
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


def build(engine, pkg, src, work, dest, result):
    env = host_env(src.parent)
    (src / "out").mkdir(exist_ok=True)
    out = sources.build_area(src / "out", "rv64-static", pkg.git_ref, engine.args.rebuild,
                             default="rv64-static")
    relative = str(out.relative_to(src))
    out.mkdir(parents=True, exist_ok=True)
    args = (HERE / "args.gn").read_text()
    config = out / "args.gn"
    if config.exists() and config.read_text() != args:
        raise ValueError(f"已有配置不匹配: {config}")
    if not config.exists():
        config.write_text(args)
    llvm = src / "third_party/llvm-build/Release+Asserts/bin"
    engine.reader = str(llvm / "llvm-readelf")
    engine.env["STRIP"] = str(llvm / "llvm-strip")
    result.inputs.update(cc=str(llvm / "clang"), cxx=str(llvm / "clang++"),
                         compiler=subprocess.check_output([llvm / "clang", "--version"], text=True).splitlines()[0],
                         sysroot=str(src / "build/linux/debian_trixie_riscv64-sysroot"),
                         depot_tools=DEPOT, gn=args, patch_sha256=hashlib.sha256(PATCH.read_bytes()).hexdigest())
    result.build_dir = str(out)
    engine.recorder.gn(out, relative, args)
    for stage, cmd in [
        ("sysroot", ["python3", "build/linux/sysroot_scripts/install-sysroot.py", "--arch=riscv64"]),
        ("configure", ["buildtools/linux64/gn", "gen", relative, "--fail-on-unused-args"]),
        ("build", ["third_party/ninja/ninja", "-C", relative, "-j", str(engine.jobs), "d8"]),
    ]:
        engine.run(cmd, cwd=src, env=env, log_file=engine.log_dir / f"v8_{stage}.log").check_returncode()
    bindir = dest / "usr/bin" if engine.install else work
    bindir.mkdir(parents=True, exist_ok=True)
    engine.recorder.command(["mkdir", "-p", bindir], env=env)
    for file in pkg.install_files:
        engine.recorder.command(["cp", out / file, bindir / file], env=env)
        shutil.copy(out / file, bindir / file)
