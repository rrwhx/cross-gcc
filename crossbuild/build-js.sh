#!/usr/bin/env bash
# 各引擎独立编译并验证。bundle 仅合并同一架构的分包，不需要工具链。
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/package-lib.sh"
package_init js "$@"

if [[ $package == bundle ]]; then
    root="$stage/js-$target"
    mkdir "$root"
    runtimes=(node jsc)
    if [[ $target != loongarch64-linux-gnu ]]; then runtimes+=(v8); fi
    for runtime in "${runtimes[@]}"; do
        tar -xzf "$work/part-$runtime-$target.tar.gz" -C "$root"
        jq -er --arg name "$runtime" --arg target "$target" '
            .packages[0] | select(.success and .target==$target and .package==$name)
            | "\(.package) \(.version)"' "$root/manifests/$runtime.json"
        cat "$root/manifests/$runtime-toolchain.txt"
    done > "$root/VERSIONS.txt"
    publish_package "js-$target"
    exit 0
fi

runtime=$package
program=$runtime
if [[ $runtime == v8 ]]; then
    program=d8
    export V8_SYMBOL_LEVEL=0
fi
tree="$work/stage"
manifest="$tree/manifests/$runtime.json"
bin="$tree/usr/bin"
if [[ $reuse == false ]]; then
    "$repo/crossbuild/build.py" "$runtime" "${args[@]}" --static --work-dir "$work" \
        --install-dir "$tree" --manifest "$manifest"
    if [[ $runtime == v8 ]]; then
        jq -er '.packages[0].inputs | "Compiler       : \(.compiler)\nRuntime GCC    : \(.runtime_gcc_version)"' \
            "$manifest" > "$tree/manifests/$runtime-toolchain.txt"
    else
        toolchain_versions "$prefix" "$origin" > "$tree/manifests/$runtime-toolchain.txt"
    fi
    src=$(jq -er '.packages[0].source_dir' "$manifest")
    licenses="$tree/licenses/$runtime"
    mkdir -p "$licenses"
    case "$runtime" in
        v8)
            cp "$src"/LICENSE* "$licenses/"
            cp "$src/third_party/icu/LICENSE" "$licenses/ICU-LICENSE" ;;
        node) cp "$src/LICENSE" "$licenses/" ;;
        jsc)
            cp "$src/Source/JavaScriptCore/COPYING.LIB" "$src"/Source/WTF/LICENSE* "$licenses/"
            icu=$(jq -er '.packages[0].inputs.icu_root' "$manifest")
            cp "$icu/share/doc/libicu-dev/copyright" "$licenses/ICU-copyright" ;;
    esac
fi

# 复用已有目录时也重新验证清单、实际文件、目标架构、静态链接及运行结果。
verify_static_binaries --require "$bin/$program"
python3 -B - "$repo/crossbuild" "$manifest" "$target" "$runtime" "$program" "$bin" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

sys.path.insert(0, sys.argv[1])
from toolchain import inspect_elf

manifest, target, package, program, path = sys.argv[2:]
entry, = json.loads(Path(manifest).read_text())["packages"]
if not entry["success"] or (entry["package"], entry["target"], entry["link_type"]) != (package, target, "static"):
    sys.exit("JS 构建清单与发布目标不符")
expected = {program}
if program == "d8":
    expected.update(("snapshot_blob.bin", "icudtl.dat"))
files = {Path(item["path"]).name: item["sha256"] for item in entry["outputs"]}
if set(files) != expected or {p.name for p in Path(path).iterdir()} != expected:
    sys.exit("JS 运行文件与清单不符")
for name, digest in files.items():
    p = Path(path) / name
    if p.is_symlink() or not p.stat().st_size or hashlib.sha256(p.read_bytes()).hexdigest() != digest:
        sys.exit(f"JS 运行文件校验失败: {p}")
inspect_elf(Path(path) / program, target, True)
PY

runner=()
arch=${target%%-*}
if [[ $arch != "$(uname -m)" ]]; then
    if [[ -z $qemu_dir ]]; then
        # 复用仓库 QEMU User，以支持新指令。显式 --qemu-dir 可使用本地版本。
        host="qemu-linux-$(uname -m)"
        "$repo/download-releases.py" -r latest-qemu -f "$host.tar.xz" -o "$work/downloads"
        tar -xJf "$work/downloads/latest-qemu/$host.tar.xz" -C "$work" "$host/bin/qemu-$arch"
        qemu_dir="$work/$host/bin"
    fi
    qemu=$(find_qemu_user "$arch" "$qemu_dir") || error "未找到 qemu-$arch"
    runner=("$qemu")
fi

# 切换到空目录运行，确保没有依赖源码树或调用者目录中的快照、ICU 数据。
script='const x = JSON.parse("{\"n\":42}"); const s = new Intl.NumberFormat("en-US").format(1234); (typeof print === "function" ? print : console.log)(x.n + ":" + s)'
result=$(cd "$stage" && timeout 120 "${runner[@]}" "$bin/$program" -e "$script")
[[ "$result" == "42:1,234" ]] || error "$target $program 运行结果异常: $result"
ok "$target $program 静态运行测试通过"
part="part-$runtime-$target.tar.gz"
tar -czf "$stage/$part" -C "$tree" usr manifests licenses
mv -f "$stage/$part" "$out/"
ok "已生成 $out/$part"
