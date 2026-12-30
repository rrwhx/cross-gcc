"""按配方声明收集产物，处理安装、strip、摘要和目标 ELF 校验。"""
import hashlib
import os
from pathlib import Path
import shutil

import toolchain


def snapshot(root: Path) -> dict:
    """快照安装树现有文件 (用于区分本包新增了哪些文件)

    多个包共用同一个 --install-dir 时, 不做快照就会把先前包的
    产物算成本包的 (CI 实测: coremark/fio 的产物列表里出现了 lz4)。
    """
    snap = {}
    if not Path(root).exists():
        return snap
    for p in Path(root).rglob("*"):
        if p.is_file() and not p.is_symlink():
            try:
                st = p.stat()
                snap[p] = (st.st_size, st.st_mtime_ns)
            except OSError:
                continue
    return snap


def _is_elf(p: Path) -> bool:
    """按 magic 判定 ELF, 用于排除 configure/*.py 等可执行的源码脚本"""
    try:
        with open(p, "rb") as f:
            return f.read(4) == b"\x7fELF"
    except OSError:
        return False


def install_declared(engine, pkg, build_dir, inst_dir):
    """执行 install_files 声明的产物拷贝 (适用于无 install 目标的项目)"""
    for src_rel, dest_abs in pkg.install_files.items():
        src = build_dir / src_rel
        if not src.is_file():
            raise RuntimeError(f"install_files 源不存在: {src}")
        dest = inst_dir / dest_abs.lstrip("/")
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dest)
        mode = 0o755 if dest.parent.name in ("bin", "sbin") else 0o644
        dest.chmod(mode)
        if engine.recorder:
            engine.recorder.command(["mkdir", "-p", dest.parent], env=engine.env)
            engine.recorder.command(["install", f"-m{mode:o}", src, dest], env=engine.env)


def _installed_paths(build_dir, inst_dir, pre):
    paths = set()
    manifest = Path(build_dir) / "install_manifest.txt"
    if manifest.exists() and (Path(build_dir) / "CMakeCache.txt").exists():
        for item in manifest.read_text().splitlines():
            rel = Path(item.lstrip("/"))
            if ".." not in rel.parts:
                paths.add(Path(inst_dir) / rel)
    paths.update(p for p, stat in snapshot(inst_dir).items() if pre.get(p) != stat)
    return paths


def _discover(root, pkg):
    if pkg.program:
        return set(root.rglob(pkg.program))
    paths = set()
    for pat in ("*.a", "*.so", "*.so.*", "*.dylib"):
        paths.update(root.rglob(pat))
    candidates = list(root.iterdir())
    if pkg.pkg_type == "executable":
        candidates.extend(root.rglob(pkg.name))
    for p in candidates:
        if p.is_file() and os.access(p, os.X_OK) and _is_elf(p):
            paths.add(p)
    return paths


def collect(engine, pkg, build_dir, inst_dir, pre):
    # 声明了路径时按路径校验，避免宿主工具或旧安装树中的同名程序混入。
    declared = set()
    programs = set()
    for src, dst in pkg.install_files.items():
        path = inst_dir / dst.lstrip("/") if engine.install else build_dir / src
        if not path.is_file() or path.is_symlink():
            raise RuntimeError(f"缺少声明产物: {path}")
        declared.add(path)
        dest = Path(dst)
        if dest.name == pkg.program or (not pkg.program and dest.parent.name in ("bin", "sbin")):
            programs.add(path)

    if engine.install:
        paths = declared | _installed_paths(build_dir, inst_dir, pre)
    else:
        paths = declared or _discover(build_dir, pkg)

    expected = pkg.program or (pkg.name if pkg.pkg_type == "executable" else "")
    if not programs and expected:
        programs = {p for p in paths if p.name == expected}
    selected = programs if declared or pkg.program else paths
    entries = _record(engine, paths, selected)
    if hasattr(engine, "reader"):
        _verify(engine, pkg, entries, selected, programs, expected)
    return entries


def _record(engine, paths, selected):
    files = [p for p in sorted(paths) if not p.is_symlink() and p.is_file()]
    # 两个命令可能共用同一 inode。先完成全部 strip，再记录包括硬链接在内的摘要。
    if engine.install and engine.args.strip:
        for p in files:
            if (p not in selected or p.parent.name not in ("bin", "sbin")
                    or not os.access(p, os.X_OK) or not _is_elf(p)):
                continue
            cmd = [engine.env.get("STRIP", "strip"), str(p)]
            if engine.run(cmd, env=engine.env).returncode != 0:
                raise RuntimeError(f"strip 失败: {p}")
    entries = []
    for p in files:
        try:
            checksum = hashlib.sha256()
            with p.open("rb") as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    checksum.update(chunk)
            entries.append({
                "path": str(p),
                "size": p.stat().st_size,
                "sha256": checksum.hexdigest(),
            })
        except OSError as exc:
            raise RuntimeError(f"读取产物失败: {p}") from exc
    return entries


def _verify(engine, pkg, entries, selected, programs, expected):
    checked = set()
    for entry in entries:
        path = Path(entry["path"])
        if path not in selected or not os.access(path, os.X_OK) or not _is_elf(path):
            continue
        entry["elf"] = toolchain.inspect_elf(
            path, engine.target, engine.args.linkage == "static",
            engine.args.mabi, engine.reader, engine.args.march,
            vector=engine.options.get("riscv", {}).get("vector"),
            probe=engine.options.get("probe"), recorder=engine.recorder)
        if engine.args.static_libs and any(
                dep.startswith(f"lib{pkg.name}.so") for dep in entry["elf"]["needed"]):
            raise RuntimeError(f"{path}: 仍动态依赖编解码库")
        checked.add(path)
    if programs - checked or (expected and not programs):
        missing = ", ".join(sorted(map(str, programs - checked))) or expected
        raise RuntimeError(f"未找到目标 ELF 程序: {missing}")
