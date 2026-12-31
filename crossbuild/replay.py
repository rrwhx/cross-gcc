"""从实际执行的参数生成独立 Bash 脚本，复用准备好的源码和工具链。"""
import os
from pathlib import Path
import re
import shlex

class Recorder:
    def __init__(self, log_dir, result):
        self.result = result
        self.path = log_dir / result.package / "reproduce.sh"
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.log = self.path.with_name("commands.log")
        self.log.write_text("")
        self.mapping = {}
        self.base_env = os.environ.copy()
        self.env_functions = {}
        self.cwd = None
        self.path.write_text("""#!/usr/bin/env bash
set -euo pipefail
# 请先加载运行 build.py 时的基础环境。脚本只重放构建过程中的环境变化。
# 使用本机已准备的源码和工具链。在独立目录中构建，保留结果供检查。
RUN=$(mktemp -d "${TMPDIR:-/tmp}/crossbuild.XXXXXXXX")
echo "复现目录: $RUN"
mkdir -p "$RUN/build" "$RUN/install" "$RUN/tools"
""")
        self.path.chmod(0o700)

    def note(self, line):
        with self.log.open("a") as stream:
            print(line, file=stream)
        print(line, flush=True)

    def write(self, line):
        with self.path.open("a") as stream:
            print(line, file=stream)

    def quote(self, value):
        # 仅展开由框架定义的路径变量，原始参数中的 $、反引号和空格按字面处理。
        value = str(value)
        if not self.mapping:
            return shlex.quote(value)
        pattern = "(" + "|".join(re.escape(s) for s in sorted(self.mapping, key=len, reverse=True)) + ")"
        return "".join(self.mapping[s] if s in self.mapping else shlex.quote(s)
                       for s in re.split(pattern, value) if s) or "''"

    def setup(self, pkg, src, build, install, env):
        self.mapping = {str(src): '"$SRC"', str(build): '"$RUN/build"',
                        str(install): '"$RUN/install"'}
        self.note(f"[{pkg.name}] {self.result.target} {self.result.link_type} 源码: {src}")
        if self.result.inputs.get("toolchain_dir"):
            self.note("[工具链] " + self.result.inputs["toolchain_dir"])
        self.write("SRC=" + shlex.quote(str(src)))
        self.write('test -d "$SRC"')
        commit = self.result.inputs.get("git_commit")
        if commit:
            self.write("(")
            self.write('unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR\nunset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES')
            self.write('test "$(git -C "$SRC" rev-parse HEAD)" = ' + shlex.quote(commit))
            self.write(")")
        for key in ("CC", "CXX"):
            wrapper = Path(env[key])
            if wrapper.parent.parent.name == ".compilers":
                target = '"$RUN/tools/' + key.lower() + '"'
                self.mapping[str(wrapper)] = target
                script = wrapper.read_text()
                self.write("printf '%s' " + shlex.quote(script) + " > " + target)
                self.write("chmod +x " + target)
                self.note(f"[{key}] {script.splitlines()[-1]}")
        if pkg.build_system in ("autotools", "make"):
            self.write('cp -RL "$SRC/." "$RUN/build/"')
        elif pkg.needs_source_copy:
            self.write('cp -RL "$SRC" "$RUN/build/source"')

    def dependencies(self, records, installed):
        """重放时复用已准备的依赖，避免空的安装目录导致意外使用宿主库。"""
        for record in records:
            if not installed or self.result.package in ("git", "pigz"):
                path = shlex.quote(record.build_dir)
                self.write(f'test -d {path} || {{ echo "请先构建依赖 {record.package}" >&2; exit 1; }}')
                continue
            root = Path(record.install_dir)
            files = [Path(entry["path"]).relative_to(root) for entry in record.outputs]
            files = [str(f) for f in files if f.parts[:2] in (("usr", "include"), ("usr", "lib"), ("usr", "lib64"))]
            if files:
                self.write("dep=" + shlex.quote(str(root)))
                self.write("for file in " + shlex.join(files) + "; do")
                self.write('    mkdir -p "$RUN/install/${file%/*}"')
                self.write('    cp "$dep/$file" "$RUN/install/$file"')
                self.write("done")

    def gn(self, out, relative, args):
        self.note(f"[GN] {out}/args.gn\n{args.rstrip()}")
        self.write('mkdir -p "$SRC/out"')
        self.write('GN_OUT=$(mktemp -d "$SRC/out/replay.XXXXXXXX")')
        self.mapping[str(out)] = '"$GN_OUT"'
        self.mapping[relative] = '"$GN_OUT"'
        self.write("cat > \"$GN_OUT/args.gn\" <<'CROSSBUILD_GN'\n" + args.rstrip() + "\nCROSSBUILD_GN")

    def command(self, cmd, cwd=None, env=None, *, replay_only=False, suffix=""):
        env = os.environ if env is None else env
        line = shlex.join([str(v) for v in cmd])
        if not replay_only:
            self.result.commands.append(line)
        self.write("")
        if cwd and self.cwd != str(cwd):
            self.write("cd -- " + self.quote(cwd))
            self.cwd = str(cwd)
        # 每组差异只定义一次。子 shell 退出后自动恢复调用者的环境。
        changes = []
        for key in sorted(self.base_env.keys() | env.keys()):
            value = env.get(key)
            original = self.base_env.get(key)
            if value == original:
                continue
            if not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*", key):
                raise ValueError(f"无法在 Bash 中重放环境变量 {key!r}")
            if value is None:
                changes.append(f"unset {key}")
                continue
            if key == "PATH" and original and value.endswith(":" + original):
                quoted = self.quote(value[:-len(original)]) + '"$PATH"'
            else:
                quoted = self.quote(value)
            changes.append(f"export {key}={quoted}")

        invocation = " ".join(self.quote(v) for v in cmd)
        if changes:
            block = tuple(changes)
            if block not in self.env_functions:
                name = f"build_env_{len(self.env_functions) + 1}"
                self.env_functions[block] = name
                self.write(f"{name}() (")
                for change in changes:
                    self.write("    " + change)
                self.write('    "$@"')
                self.write(")")
                if not replay_only:
                    self.note("[环境] " + " ".join(change.split("=", 1)[0] for change in changes))
            invocation = self.env_functions[block] + " " + invocation
        self.write(invocation + suffix)
        if not replay_only:
            prefix = f"cd {shlex.quote(str(cwd))} && " if cwd else ""
            self.note("$ " + prefix + line)

    def verify(self, cmd, static):
        self.command(cmd, env=dict(os.environ, LC_ALL="C"), suffix=' | tee "$RUN/elf.txt"')
        if static:
            self.write('if grep -Eq "^[[:space:]]*INTERP[[:space:]]|\\(NEEDED\\)" "$RUN/elf.txt"; then exit 1; fi')

    def finish(self):
        if not self.result.success:
            self.note("[失败] " + self.result.error)
            self.write('echo "原构建在此阶段失败，以上为已记录的步骤" >&2; exit 1')
        print(f"[复现] {self.path}", flush=True)
