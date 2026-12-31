"""把包规格和覆盖项解析成有序计划。这里不执行编译和下载。"""
from dataclasses import dataclass
import os
from pathlib import Path
import re
import sys
from typing import Optional

import sources


@dataclass
class PackageRequest:
    name: str
    version: str = ""
    src: str = ""

    def set(self, field, value):
        if not value:
            raise ValueError(f"{self.name}: --{field} 不能为空")
        if getattr(self, field):
            raise ValueError(f"{self.name}: 重复指定 --{field}")
        setattr(self, field, value)


@dataclass(frozen=True)
class Step:
    pkg: object
    link: str
    direct: bool
    source: Optional[sources.Source]
    jobs: int
    version_override: bool


def parse_spec(spec):
    # 只解析等号左侧，URL 中的 @、逗号和查询参数原样保留。
    left, eq, src = spec.partition("=")
    name, at, version = left.partition("@")
    if not name:
        raise ValueError(f"缺少包名: {spec!r}")
    request = PackageRequest(name)
    if at:
        request.set("version", version)
    if eq:
        request.set("src", src)
    return request


def order(names, packages):
    """稳定拓扑排序，环和缺失依赖都给出引用路径。"""
    done, stack, result = set(), [], []

    def visit(name):
        if name in done:
            return
        if name in stack:
            raise ValueError("循环依赖: " + " -> ".join(stack[stack.index(name):] + [name]))
        if name not in packages:
            raise ValueError("未知包: " + " -> ".join(stack + [name]) + "（用 --list 查看）")
        stack.append(name)
        for dep in packages[name].dependencies:
            visit(dep)
        stack.pop()
        done.add(name)
        result.append(name)

    for name in names:
        visit(name)
    return result


def requests(args, packages, benchmarks):
    group = args.release or args.all or args.benchmarks
    if group and args.packages:
        raise ValueError("位置参数不能与 --release、--all 或 --benchmarks 混用")
    if args.release:
        specs = [name for name, pkg in packages.items() if pkg.release_default]
    elif args.benchmarks:
        specs = benchmarks
    elif args.all:
        specs = [name for name, pkg in packages.items() if pkg.pkg_type == "library"]
    else:
        specs = args.packages

    roots = {}
    for spec in specs:
        req = parse_spec(spec)
        if req.name not in packages:
            raise ValueError(f"未知包: {req.name}（用 --list 查看）")
        current = roots.setdefault(req.name, PackageRequest(req.name))
        for field in ("version", "src"):
            if getattr(req, field):
                current.set(field, getattr(req, field))

    skipped = {k for raw in args.skip for k in raw.split(",")}
    if skipped - packages.keys():
        raise ValueError("--skip 包名无效: " + ", ".join(sorted(skipped - packages.keys())))
    for name in skipped:
        roots.pop(name, None)
    if not roots:
        raise ValueError("请指定包名或选择 --release、--benchmarks、--all")
    names = order(roots, packages)
    if skipped.intersection(names):
        raise ValueError("不能跳过必需依赖: " + ", ".join(sorted(skipped.intersection(names))))
    selected = {name: roots.get(name, PackageRequest(name)) for name in names}
    for field in ("version", "src"):
        for raw in getattr(args, field):
            name, eq, value = raw.partition("=")
            if not eq or not re.fullmatch(r"[\w.+-]+", name):
                if group or len(roots) != 1:
                    raise ValueError(f"多包和集合构建需要 --{field} 包名=值")
                name, value = next(iter(roots)), raw
            if name not in selected:
                raise ValueError(f"--{field} 指定了未选中的包: {name}")
            selected[name].set(field, value)
    return selected, roots


def check(pkg, args, source):
    if pkg.arches and args.cpu not in pkg.arches:
        raise ValueError(f"{pkg.name} 不支持 {args.cpu}，支持 {', '.join(pkg.arches)}")
    if pkg.linux_only and (not sys.platform.startswith("linux") or
                           (args.target and "-linux-" not in args.target)):
        raise ValueError(f"{pkg.name} 要求 Linux 宿主和目标")
    if pkg.glibc_only and args.target and not args.target.endswith("-linux-gnu"):
        raise ValueError(f"{pkg.name} 需要 Linux glibc 工具链")
    if pkg.name == "v8":
        if args.flags or args.cc or args.cxx or args.llvm:
            raise ValueError("V8 使用内置 Clang 和默认 ISA，请指定目标或 GCC 运行库工具链")
        if source and source.kind != "directory":
            raise ValueError("V8 需要完整的本地工作树及配套 depot_tools")


def resolve(args, packages, benchmarks, stems, job_limit):
    if args.fetch and args.rebuild:
        raise ValueError("--fetch 与 --rebuild 不能组合")
    selected, roots = requests(args, packages, benchmarks)
    if "v8" in selected and len(selected) != 1:
        raise ValueError("V8 必须单独构建")
    if not args.no_install and not args.fetch and {"python", "python-dynamic"} <= selected.keys():
        raise ValueError("两种 Python 都安装 usr/bin/python3，请分开构建或指定 --no-install")
    steps = []
    for req in selected.values():
        pkg = packages[req.name]
        src = sources.parse(req.src, pkg.single_file) if req.src else None
        check(pkg, args, src)
        pkg = sources.override(pkg, req.version, src, stems.get(req.name))
        link = "fetch" if args.fetch else pkg.resolve_linkage(args.linkage)
        steps.append(Step(pkg, link, req.name in roots, src, job_limit(pkg), bool(req.version)))
    return steps


def read_limit(path):
    try:
        return Path(path).read_text().strip()
    except OSError:
        return ""


def cpu_count():
    """进程实际可用核数，同时考虑亲和性和容器配额。"""
    count = os.cpu_count() or 1
    if hasattr(os, "sched_getaffinity"):
        try:
            count = len(os.sched_getaffinity(0))
        except OSError:
            pass
    quota = read_limit("/sys/fs/cgroup/cpu.max").split()
    if not quota:
        quota = [read_limit(f"/sys/fs/cgroup/cpu/cpu.cfs_{k}_us") for k in ("quota", "period")]
    if len(quota) == 2 and all(x.isdigit() and int(x) > 0 for x in quota):
        count = min(count, (int(quota[0]) + int(quota[1]) - 1) // int(quota[1]))
    return max(count, 1)


def available_mb():
    mem = re.search(r"^MemAvailable:\s+(\d+)", read_limit("/proc/meminfo"), re.M)
    limits = [int(mem[1]) // 1024] if mem else []
    for cap, usage in (("memory.max", "memory.current"),
                       ("memory/memory.limit_in_bytes", "memory/memory.usage_in_bytes")):
        limit, used = (read_limit("/sys/fs/cgroup/" + path) for path in (cap, usage))
        if limit.isdigit() and used.isdigit():
            limits.append(max(0, int(limit) - int(used)) // 1048576)
    return min(limits) if limits else None


def jobs_for(pkg, manual, cpus, memory):
    if manual is not None:
        return manual
    if pkg.job_memory_mb and memory is not None:
        return max(1, min(cpus, memory // pkg.job_memory_mb))
    return cpus
