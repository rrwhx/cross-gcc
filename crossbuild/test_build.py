"""离线回归测试，直接运行 python3 -B crossbuild/test_build.py。"""
import fcntl
from contextlib import nullcontext, redirect_stdout
import io
import json
import os
import runpy
import shutil
import sys
from types import SimpleNamespace
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import artifacts
import build
import replay
import plan
import toolchain
import sources

ROOT = Path(__file__).resolve().parent


class CrossBuildTest(unittest.TestCase):
    @unittest.skipUnless(sys.platform.startswith("linux") and shutil.which("cmake"), "需要 Linux CMake")
    def test_cmake_environment(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "src/source"
            src.mkdir(parents=True)
            (src / "main.c").write_text("int main(void) { return 0; }\n")
            (src / "CMakeLists.txt").write_text(
                "cmake_minimum_required(VERSION 3.15)\nproject(test C)\n"
                'file(APPEND "${CMAKE_BINARY_DIR}/value" "$ENV{CMAKE_PREFIX_PATH}")\n'
                "add_executable(x265 main.c)\ninstall(TARGETS x265 DESTINATION bin)\n")
            for prefix in ("first", "second", "second"):
                subprocess.run([ROOT / "build.py", "--native", "--shared", "x265",
                                "--src", src.parent, "--work-dir", root / "work"],
                               env=dict(os.environ, CMAKE_PREFIX_PATH=prefix),
                               capture_output=True, check=True)
            values = [p.read_text() for p in (root / "work").rglob("value")]
            self.assertCountEqual(values, ["first", "second"])

    @unittest.skipUnless(sys.platform.startswith("linux") and shutil.which("make"), "需要 Linux Make")
    def test_champsim_outputs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "src"
            src.mkdir()
            cmd = [ROOT / "build.py", "--native", "--shared", "champsim",
                   "--src", src, "--work-dir", root / "work"]
            (src / "Makefile").write_text("all:\n\tmkdir -p bin\n\tcp /bin/true bin/champsim\n")
            subprocess.run(cmd, capture_output=True, check=True)
            self.assertTrue((root / "work/install/usr/bin/champsim").is_file())
            subprocess.run(cmd + ["--no-install"], capture_output=True, check=True)
            (src / "Makefile").write_text("all:\n\ttrue\n")
            for extra in ([], ["--no-install"]):
                run = subprocess.run(cmd + extra, capture_output=True, text=True)
                self.assertNotEqual(run.returncode, 0)
                self.assertIn("champsim", run.stdout + run.stderr)

    def test_v8_outputs(self):
        recipe = runpy.run_path(str(ROOT / "packages/v8/package.py"))["recipe"]
        pkg = recipe(SimpleNamespace)
        args = SimpleNamespace(strip=False, linkage="static", mabi=None, march=None, static_libs=False)
        engine = SimpleNamespace(args=args, reader="readelf", options={}, recorder=None,
                                 target="riscv64-linux-gnu", install=False)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dest = root / "install"
            for install in (False, True):
                engine.install = install
                folder = dest / "usr/bin" if install else root
                folder.mkdir(parents=True, exist_ok=True)
                for name in ("d8", "snapshot_blob.bin", "icudtl.dat"):
                    (folder / name).write_bytes(b"\x7fELF")
                    (folder / name).chmod(0o755)
                if install:
                    (dest / "host").mkdir()
                    shutil.copy(folder / "d8", dest / "host/d8")
                with patch.object(toolchain, "inspect_elf", return_value={}) as inspect:
                    outputs = artifacts.collect(engine, pkg, root, dest, {})
                    self.assertEqual(len(outputs), 4 if install else 3)
                    inspect.assert_called_once()
                    self.assertEqual(inspect.call_args.args[0], folder / "d8")
                (folder / "icudtl.dat").unlink()
                with self.assertRaisesRegex(RuntimeError, "icudtl.dat"):
                    artifacts.collect(engine, pkg, root, dest, {})

    def cli(self, *args, success=True):
        p = subprocess.run([ROOT / "build.py", "--dry-run", *args],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.assertEqual(p.returncode == 0, success, p.stdout)
        return p.stdout

    def test_variants(self):
        self.assertIn("目标: native", self.cli("coremark"))
        default = self.cli("coremark", "--toolchain", "riscv64-gcc16", "--profile", "rv64gc")
        self.assertIn("riscv64-gcc16-rv64gc-static-", default)
        self.assertNotIn("-march=", self.cli("coremark"))
        self.assertRegex(default, r"参数: -march=rv64gc\s*\n")
        rva = self.cli("coremark", "--toolchain", "riscv64-gcc16",
                       "--profile", "rva23u64", "--mabi", "lp64d")
        self.assertIn("-march=rva23u64 -mabi=lp64d", rva)
        override = self.cli("x265", "--profile", "rv64gc", "--march", "rv64gcv",
                            "--shared", "--toolchain", "riscv64-clang22")
        self.assertIn("riscv64-clang22-rv64gc-shared-", override)
        self.assertIn("-march=rv64gcv", override)
        self.assertIn("static-libs", self.cli("x264", "x265", "--static-libs"))

    def test_toolchain_paths(self):
        cfg = json.loads((ROOT / "configs/toolchains/riscv64-clang23.json").read_text())
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "crossbuild"
            with patch.object(toolchain, "ROOT", root):
                for key in ("root", "llvm"):
                    fallback = cfg["fallback_" + key]
                    self.assertEqual(toolchain.preset_path(cfg, key, quiet=True), cfg[key])
                    (root.parent / fallback).mkdir(parents=True)
                    self.assertEqual(toolchain.preset_path(cfg, key, quiet=True), fallback)
                    (root.parent / cfg[key]).mkdir(parents=True)
                    self.assertEqual(toolchain.preset_path(cfg, key, quiet=True), cfg[key])

    def test_invalid_options(self):
        for options in [("--static", "--shared"), ("--toolchain", "missing"),
                        ("--profile", "rv64gc", "--toolchain", "aarch64-gcc15"),
                        ("--static-libs",), ("--native", "--target", "riscv64-linux-gnu")]:
            with self.subTest(options=options):
                self.cli("coremark", *options, success=False)
        self.cli("v8", "--profile", "rv64gcv", success=False)
        self.cli("v8", "--shared", success=False)

    def test_v8(self):
        self.assertIn("riscv64-linux-gnu", self.cli("v8", "--target", "riscv64-linux-gnu"))
        module = runpy.run_path(str(ROOT / "packages/v8/package.py"))
        with patch("shutil.which", side_effect=AssertionError("显式工具链不应回退到系统 GCC")):
            self.assertEqual(module["runtime_gcc"]("riscv64-linux-gnu", {}, "/sdk/bin/alias-gcc"),
                             "/sdk/bin/alias-gcc")
        self.cli("v8", "--target", "i686-linux-gnu", success=False)
        self.assertIn("riscv64-linux-gnu", self.cli("v8", "--toolchain", "riscv64-gcc16"))
        self.cli("v8", "--toolchain", "riscv64-gcc16-musl", success=False)
        if sys.platform.startswith("linux") and os.uname().machine + "-linux-gnu" in module["TARGETS"]:
            native = self.cli("v8", "--native")
            self.assertIn(os.uname().machine + "-linux-gnu", native)
        with tempfile.TemporaryDirectory() as tmp:
            for filename in ("libgcc.a", "libgcc_eh.a", "libc.a", "crt1.o"):
                (Path(tmp) / filename).touch()
            for arch, cpu in (("x86_64", "x64"), ("aarch64", "arm64"), ("riscv64", "riscv64")):
                target = arch + "-linux-gnu"
                self.assertIn("build_v8", self.cli("v8", "--target", target))
                def locate(cmd, **kwargs):
                    return str(Path(tmp) / cmd[1].split("=")[1])
                with patch("subprocess.check_output", locate):
                    args, _, _ = module["gn_args"](target, os.environ, "gcc")
                self.assertIn(f'target_cpu = "{cpu}"', args.splitlines())
                self.assertIn(f'v8_target_cpu = "{cpu}"', args.splitlines())
                self.assertIn("v8_d8_static = true", args)
                self.assertNotIn("riscv_use_rvv", args)

    def test_javascript_packages(self):
        self.assertTrue({"node", "jsc", "v8"}.isdisjoint(build.release_set()))
        for pkg in ("node", "jsc", "v8"):
            self.assertEqual(build.PACKAGES[pkg].default_linkage, "static")
            self.cli(pkg, "--shared", success=False)
        for target in ("x86_64", "aarch64", "riscv64", "loongarch64"):
            self.cli("node", "jsc", "--target", target + "-linux-gnu")
        self.cli("v8", "--target", "loongarch64-linux-gnu", success=False)
        self.cli("v8", "node", success=False)

    def test_v8_cache_guards(self):
        module = runpy.run_path(str(ROOT / "packages/v8/package.py"))
        pkg = module["recipe"](SimpleNamespace)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            engine = SimpleNamespace(src_dir=root, args=SimpleNamespace(sources={}))
            tools = root / "depot_tools"
            src = root / "v8"
            def git(repo, *args):
                return subprocess.check_output(["git", "-C", repo, *args], text=True).strip()
            for repo, url in [(tools, module["TOOLS_URL"]), (src, pkg.git_url)]:
                repo.mkdir()
                git(repo, "init", "-q")
                git(repo, "remote", "add", "origin", url)
                (repo / "file").write_text("clean")
                git(repo, "add", "file")
                git(repo, "-c", "user.name=test", "-c", "user.email=test@example.org",
                    "commit", "-qm", "test")
            module["source"].__globals__["DEPOT"] = git(tools, "rev-parse", "HEAD")
            pkg.git_ref = git(src, "rev-parse", "HEAD")
            stamp = root / ".v8-synced"
            stamp.write_text("invalid")
            with self.assertRaisesRegex(ValueError, "同步记录"):
                module["source"](engine, pkg)
            stamp.write_text(pkg.git_ref)
            (src / "extra").touch()
            with self.assertRaisesRegex(ValueError, "未跟踪"):
                module["source"](engine, pkg)
            (tools / "file").write_text("dirty")
            with self.assertRaisesRegex(ValueError, "depot_tools"):
                module["source"](engine, pkg)

    def test_champsim(self):
        self.assertRegex(self.cli("champsim", "--native"), r"champsim\s+framework\s+\S+\s+build_champsim\s+shared")
        self.cli("champsim", "--native", "--shared")
        self.cli("champsim", "--native", "--static", success=False)
        for force in ("--shared", "--static"):
            self.cli("coremark", "champsim", "--native", force, success=False)

    @unittest.skipUnless(sys.platform.startswith("linux") and shutil.which("gcc"), "需要 Linux GCC")
    def test_mixed_linkage(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, target, output in [("coremark", "compile", "out/coremark.exe"),
                                         ("champsim", "all", "bin/champsim")]:
                src = root / name
                src.mkdir()
                (src / "main.c").write_text("int main(void) { return 0; }\n")
                (src / "Makefile").write_text(
                    f"{target}:\n\tmkdir -p {Path(output).parent}\n"
                    f"\t$(CC) main.c $(LDFLAGS) -o {output}\n")
            cmd = ["build.py", "coremark", "champsim", "--native", "--work-dir", str(root / "work"),
                   "--manifest", str(root / "results.json")]
            def local_source(engine, pkg):
                return nullcontext((root / pkg.name, ""))
            with patch.object(sys, "argv", cmd), patch.object(sources, "checkout", local_source), \
                    patch.object(sources, "CACHE", root / "cache"), redirect_stdout(io.StringIO()):
                build.main()
            packages = json.loads((root / "results.json").read_text())["packages"]
            self.assertEqual([p["link_type"] for p in packages], ["static", "shared"])
            self.assertEqual([p["inputs"]["probe"]["dynamic"] for p in packages], [False, True])
            self.assertEqual([p["outputs"][0]["elf"]["dynamic"] for p in packages], [False, True])

    def test_riscv_macros(self):
        for vector in (True, False):
            macros = "#define __riscv_xlen 64\n"
            if vector:
                macros += "#define __riscv_vector 1\n"
            with patch("subprocess.check_output", return_value=macros):
                env = {"CC": "wrapper"}
                self.assertEqual(toolchain.probe_riscv(env, "riscv64-linux-gnu")["vector"], vector)
                with self.assertRaisesRegex(ValueError, "__riscv_xlen"):
                    toolchain.probe_riscv(env, "riscv32-linux-gnu")

    def test_elf(self):
        header = "Data: little endian\nClass: ELF64\nMachine: RISC-V\nFlags: 0x5, RVC, double-float ABI\n"
        def inspect(extra, target="riscv64-linux-gnu", abi="lp64d", kind="EXEC"):
            with patch("subprocess.check_output", return_value=header + f"Type: {kind}\n" + extra):
                return toolchain.inspect_elf("test", target, True, abi, march="rv64gc", vector=False)
        self.assertFalse(inspect(" DYNAMIC 0x0", kind="DYN")["dynamic"])
        for extra in (" INTERP 0x0", "(NEEDED) Shared library: [libc.so.6]",
                      "Tag_RISCV_arch: rv64i2p1_v1p0"):
            with self.assertRaises(ValueError):
                inspect(extra)
        with self.assertRaises(ValueError):
            inspect("", "aarch64-linux-gnu")
        with self.assertRaises(ValueError):
            inspect("", abi="lp64")

    def test_release(self):
        with tempfile.TemporaryDirectory() as tmp:
            text = self.cli("--release", "--static", "--work-dir", tmp)
            self.assertFalse(list(Path(tmp).iterdir()))
            for name in ("coremark", "mbw", "fio", "strace", "stress-ng", "iperf3", "sqlite3"):
                self.assertIn(name, text)

    def test_benchmark_packages(self):
        names = (ROOT / "benchmarks.txt").read_text().splitlines()
        self.assertEqual(names, sorted(set(names)))
        for name in names:
            pkg = build.PACKAGES[name]
            self.assertTrue(pkg.supports_static, name)
            if pkg.git_url:
                self.assertRegex(pkg.git_ref, r"^[a-f0-9]{40}$")
        for arch in ("x86_64", "aarch64", "riscv64"):
            self.cli("--benchmarks", "--static", "--target", arch + "-linux-gnu")

    def test_compression_recipes(self):
        tools = {"gzip", "bzip2", "xz", "libdeflate", "brotli", "pigz"}
        self.assertTrue(tools.issubset(build.release_set()))
        self.assertTrue({"7zip", "lzbench"}.isdisjoint(build.release_set()))
        self.assertEqual(plan.order(["pigz", "zlib"], build.PACKAGES), ["zlib", "pigz"])
        self.cli("pigz", "--skip", "zlib", success=False)
        for name in tools | {"7zip", "lzbench"}:
            pkg = build.PACKAGES[name]
            self.assertEqual(pkg.default_linkage, "static")
            self.assertIn(pkg.version, pkg.archive_name)
            self.assertIn(pkg.version, pkg.archive_source(dict(os.environ, CN="0", MIRROR="")))

    def test_hardlink_digest_after_strip(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp) / "bin"
            folder.mkdir()
            program = folder / "libdeflate-gzip"
            alias = folder / "libdeflate-gunzip"
            program.write_bytes(b"\x7fELFdebug")
            program.chmod(0o755)
            os.link(program, alias)

            def strip(cmd, env):
                Path(cmd[-1]).write_bytes(b"\x7fELF")
                return SimpleNamespace(returncode=0)

            engine = SimpleNamespace(install=True, args=SimpleNamespace(strip=True), env={}, run=strip)
            entries = artifacts._record(engine, {program, alias}, {program})
            self.assertEqual([e["size"] for e in entries], [4, 4])
            self.assertEqual(entries[0]["sha256"], entries[1]["sha256"])

    def test_source_options(self):
        self.cli("x264", "x265", "--src", ".", success=False)
        self.cli("x264", "--rebuild", "--fetch", success=False)
        with tempfile.TemporaryDirectory() as temp:
            src = Path(temp) / "local"
            src.mkdir()
            (src / "local.txt").write_text("work")
            output = subprocess.check_output([
                ROOT / "build.py", "coremark", "--src", src,
                "--target", "missing-linux-gnu", "--fetch", "--work-dir", Path(temp) / "build"
            ], text=True)
            self.assertIn(str(src), output)
            self.assertEqual([f.name for f in src.iterdir()], ["local.txt"])

    def test_package_plan(self):
        def request(*packages, versions=(), src=()):
            args = SimpleNamespace(packages=packages, version=versions, src=src, release=False,
                                   benchmarks=False, all=False, skip=[])
            return plan.requests(args, build.PACKAGES, [])[0]
        url = "https://example.org/x@2.tar.xz?q=a=b,c"
        local = request("pigz=./pigz", versions=["zlib=1.3.1"])
        self.assertEqual(list(local), ["zlib", "pigz"])
        self.assertEqual(local["zlib"].version, "1.3.1")
        self.assertEqual(local["pigz"].src, "./pigz")
        self.assertEqual(request("pigz", src=[url])["pigz"].src, url)
        self.assertEqual(request("zlib@1.3.1=" + url)["zlib"].src, url)
        self.assertEqual(request("zlib", versions=["1.3.1"])["zlib"].version, "1.3.1")
        for packages, versions in [(("zlib", "xz"), ["1"]), (("zlib@1",), ["2"]),
                                   (("zlib",), ["pigz=2"]), (("unknown",), [])]:
            with self.assertRaises(ValueError):
                request(*packages, versions=versions)
        pair = {"a": SimpleNamespace(dependencies=["b"]), "b": SimpleNamespace(dependencies=["a"])}
        with self.assertRaisesRegex(ValueError, "a -> b -> a"):
            plan.order(["a"], pair)

    def test_version_overrides(self):
        for name, version, filename in (("zlib", "1.3.1", "zlib-1.3.1.tar.xz"),
                                        ("sqlite3", "3.54.1", "sqlite-autoconf-3540100.tar.gz"),
                                        ("iperf3", "3.21", "iperf-3.21.tar.gz")):
            pkg = sources.override(build.PACKAGES[name], version, None, build.ARCHIVE_STEMS.get(name))
            self.assertEqual(pkg.archive_name, filename)
        self.assertEqual(sources.override(build.PACKAGES["fio"], "git:foo/bar", None).git_ref, "foo/bar")
        self.assertFalse(sources.override(build.PACKAGES["coremark"], "git", None).git_ref)
        self.assertTrue(build.PACKAGES["coremark"].git_ref)
        for spec in ("zlib@", "zlib@git", "zlib@../1", "fio@3.40", "fio@git:",
                     "fio@git:bad..ref", "v8@git", "sqlite3@123", "coremark@git=."):
            self.cli(spec, success=False)
        self.cli("python", "python-dynamic", success=False)
        self.cli("python-dynamic", "--toolchain", "riscv64-gcc16-musl", success=False)
        self.cli("jsc", "--target", "i686-linux-gnu", success=False)

    def test_toolchain_directory(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "bin").mkdir()
            (root / "bin/riscv64-linux-gnu-gcc").touch()
            for folder in (root, root / "bin"):
                self.assertEqual(toolchain.directory(str(folder), ""), (str(root), "riscv64-linux-gnu"))
            (root / "bin/aarch64-linux-gnu-gcc").touch()
            with self.assertRaises(ValueError):
                toolchain.directory(str(root), "")
        heavy = build.PACKAGES["jsc"]
        self.assertEqual(plan.jobs_for(heavy, 32, 2, 1024), 32)
        self.assertEqual(plan.jobs_for(heavy, None, 8, 1024), 1)

    def test_build_area(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            before = sources.build_area(base, "app", "profile")
            self.assertEqual(before, sources.build_area(base, "app", "profile"))
            after = sources.build_area(base, "app", "profile", rebuild=True)
            self.assertNotEqual(before, after)
            self.assertTrue(before.exists())
            self.assertEqual(after, sources.build_area(base, "app", "profile"))
            self.assertNotEqual(after, sources.build_area(base, "app", "another"))

    def test_reject_source_writes_before_setup(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            src = base / "src"
            src.mkdir()
            alias = base / "alias"
            alias.symlink_to(src)
            (src / "cc").write_text("keep")
            for flag in ("--build-dir", "--log-dir", "--install-dir", "--manifest",
                         "--download-dir", "--work-dir"):
                with self.subTest(flag=flag):
                    path = alias / "cc" if flag == "--manifest" else alias
                    result = subprocess.run([ROOT / "build.py", "--native", "coremark",
                                             "--march", "x86-64", "--src", src,
                                             "--work-dir", base / "out", flag, path],
                                            capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("外部源码", result.stderr)
                    self.assertFalse((base / "out").exists())
                    self.assertEqual(list(src.iterdir()), [src / "cc"])
                    self.assertEqual((src / "cc").read_text(), "keep")

    def test_shared_build_lock(self):
        with tempfile.TemporaryDirectory() as tmp:
            shared = Path(tmp) / "shared"
            shared.mkdir()
            with (shared / ".build.lock").open("a") as f:
                fcntl.flock(f, fcntl.LOCK_EX)
                result = subprocess.run([ROOT / "build.py", "x264", "--native",
                                         "--work-dir", Path(tmp) / "other", "--build-dir", shared],
                                        capture_output=True, text=True, timeout=10)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("正在构建", result.stderr)
                self.assertFalse((shared / ".compilers").exists())

    def test_checkout_alias(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(sources, "CACHE", Path(tmp)):
            args = SimpleNamespace(sources={})
            engine = SimpleNamespace(args=args)
            pkg = SimpleNamespace(name="demo", git_url="example", git_ref="main",
                                  git_recursive=False, source_url="", archive_name="", version="1")
            def fetch(pkg):
                src = engine.src_dir / pkg.name
                src.mkdir()
                return src, ""
            engine.fetch_source = fetch
            with sources.checkout(engine, pkg) as (src, _):
                alias = Path(tmp) / "alias"
                alias.symlink_to(src)
                self.assertEqual(sources.lock_path(alias), sources.lock_path(src))
            args.sources["demo"] = sources.parse(str(alias))
            with sources.checkout(engine, pkg):
                with sources.lock_path(src).open("a") as lock:
                    with self.assertRaises(BlockingIOError):
                        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_elf_identity(self):
        header = "Type: EXEC\nClass: ELF64\nMachine: Advanced Micro Devices X86-64\nData: little endian\n"
        with patch("subprocess.check_output", return_value=header):
            for target in ("arm-linux-gnueabihf", "mipsel-linux-gnu", "i386-linux-gnu", "other-linux"):
                with self.assertRaises(ValueError):
                    toolchain.inspect_elf("app", target, False)
            probe = toolchain.inspect_elf("app", "", False)
            for key in ("data", "machine", "elf_class"):
                with self.assertRaises(ValueError):
                    toolchain.inspect_elf("app", "", False, probe={**probe, key: "wrong"})

    @unittest.skipUnless(sys.platform.startswith("linux") and shutil.which("gcc"), "需要 Linux GCC")
    def test_no_install_nested_program(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "src"
            script = src / "Tools/Scripts/build-jsc"
            script.parent.mkdir(parents=True)
            # 用独立脚本配方覆盖嵌套路径场景，不依赖 WebKit 的实际构建系统。
            recipe = Path(tmp) / "recipe.json"
            recipe.write_text(json.dumps({"packages": [{
                "name": "nested", "version": "1", "build_system": "script",
                "build_script": ["Tools/Scripts/build-jsc"],
                "install_files": {"build_static/bin/jsc": "/usr/bin/jsc"},
            }]}))
            for command, message in [("gcc -static -x c -o build_static/bin/jsc - <<EOF\n"
                                      "int main(void){return 0;}\nEOF\ncp /bin/true helper", None),
                                     ("gcc -c -x c /dev/null -o build_static/bin/jsc && "
                                      "chmod +x build_static/bin/jsc", "ELF 类型 REL"),
                                     ("cp /bin/true build_static/bin/jsc", "INTERP"),
                                     ("true", "缺少声明产物")]:
                script.write_text("#!/bin/sh\nmkdir -p build_static/bin\n" + command + "\n")
                script.chmod(0o755)
                result = subprocess.run([ROOT / "build.py", "--native", "nested", "--recipes", recipe,
                                         "--src", src, "--no-install", "--static",
                                         "--work-dir", Path(tmp) / "work"],
                                        capture_output=True, text=True)
                if message is None:
                    self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
                    continue
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr + result.stdout)

    @unittest.skipUnless(sys.platform.startswith("linux") and shutil.which("gcc"), "需要 Linux GCC")
    def test_replay_environment(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, TEMP_INPUT="original"):
            rec = replay.Recorder(Path(tmp), SimpleNamespace(package="test", commands=[]))
            env = dict(os.environ, RECIPE_FLAG="literal $HOME", PATH="/tools:" + os.environ["PATH"])
            del env["TEMP_INPUT"]
            rec.command(["bash", "-c", 'test -z "${TEMP_INPUT+x}" && echo "$RECIPE_FLAG $PATH"'], env=env)
            rec.command(["bash", "-c", 'echo "$TEMP_INPUT $PATH ${RECIPE_FLAG-unset}"'])
            script = rec.path.read_text()
            self.assertNotIn(os.environ["PATH"], script)
            caller = dict(os.environ, TEMP_INPUT="caller", PATH="/caller:" + os.environ["PATH"])
            caller.pop("RECIPE_FLAG", None)
            output = subprocess.check_output(["bash", rec.path], env=caller, text=True)
            self.assertEqual(output.splitlines()[1:], ["literal $HOME /tools:" + caller["PATH"],
                                                      "caller " + caller["PATH"] + " unset"])

    def test_reproduce(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "source ' $HOME"
            src.mkdir()
            include = root / "include $test"
            include.mkdir()
            (include / "replay_test.h").write_text("#define STATUS 0\n")
            (src / "main.c").write_text('#include <replay_test.h>\nint main(void) { return STATUS; }\n')
            (src / "Makefile").write_text(
                "compile:\n\t@test -z \"$${C_INCLUDE_PATH+x}\"\n\t@echo logs-visible\n\tmkdir -p out\n"
                "\t$(CC) main.c -static -o out/coremark.exe\n")
            cmd = [ROOT / "build.py", "coremark", "--native", "--static",
                   "--src", src, "--strip", "--work-dir", root / "work",
                   "--log-dir", root / "logs"]
            env = dict(os.environ, TMPDIR=tmp, CPATH=str(include), UNUSED_SECRET="not-in-replay-1234")
            env.pop("C_INCLUDE_PATH", None)
            run = subprocess.run(cmd, env=env, capture_output=True, text=True, check=True)
            self.assertNotIn("logs-visible", run.stdout)
            log = root / "logs/coremark"
            self.assertIn("logs-visible", (log / "build.log").read_text())
            script = log / "reproduce.sh"
            self.assertNotIn(env["UNUSED_SECRET"], script.read_text())
            self.assertIn("readelf", (log / "commands.log").read_text())
            (root / "work").rename(root / "old-work")
            self.assertNotIn(str(include), script.read_text())
            output = subprocess.check_output(["bash", script], env=env, text=True, cwd=root)
            directory = Path(output.splitlines()[0].split(": ", 1)[1])
            subprocess.run([directory / "install/usr/bin/coremark"], check=True)
            (src / "Makefile").write_text("compile:\n\t@echo failed-command\n\t@false\n")
            run = subprocess.run(cmd + ["--verbose"], env=env, text=True, capture_output=True)
            self.assertNotEqual(run.returncode, 0)
            self.assertIn("failed-command", run.stdout)
            failed = subprocess.run(["bash", script], env=env, text=True, capture_output=True)
            self.assertNotEqual(failed.returncode, 0)
            self.assertIn("failed-command", failed.stdout)
            self.assertNotIn("readelf", script.read_text())

    def test_unknown_profile_key(self):
        with patch.object(Path, "read_text", return_value=json.dumps({"typo": True})):
            with self.assertRaises(ValueError):
                toolchain.config("profiles", "bad", ["march"])


if __name__ == "__main__":
    unittest.main()
