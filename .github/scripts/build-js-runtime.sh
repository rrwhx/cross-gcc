#!/usr/bin/env bash
# 从仓库根目录运行。每个任务只生成一个运行时，发布任务按目标合并。
set -euo pipefail
source ./lib.sh

target=${1:?缺少目标三元组}
runtime=${2:?缺少运行时}
arch=${target%%-*}
case "$runtime" in
    node|jsc) program=$runtime ;;
    v8) program=d8 ;;
    *) error "未知的 JavaScript 运行时: $runtime" ;;
esac

stage="$PWD/js-stage"
manifest="$stage/manifests/$runtime.json"
bin="$stage/usr/bin"
if [[ "${JS_CACHE_HIT:-false}" != true ]]; then
    args=(--only "$runtime" --target "$target" --static --strip
          --install-dir "$stage" --manifest "$manifest" --jobs "${JS_JOBS:-4}")
    if [[ $runtime == v8 ]]; then
        export V8_SYMBOL_LEVEL=0
    else
        args+=(--toolchain-dir "$PWD/cross-$target")
    fi
    ./crossbuild/build.py "${args[@]}"
    src=$(jq -er '.packages[0].source_dir' "$manifest")
    licenses="$stage/licenses/$runtime"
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

# 缓存命中时也重新验证清单、实际文件、目标架构、静态链接及运行结果。
verify_static_binaries --require "$bin/$program"
python3 -B - "$manifest" "$target" "$runtime" "$program" "$bin" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

sys.path.insert(0, "crossbuild")
from toolchain import inspect_elf

manifest, target, package, program, path = sys.argv[1:]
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
if [[ "$arch" != "$(uname -m)" ]]; then
    if [[ -n "${QEMU_DIR:-}" ]]; then
        runner=("$QEMU_DIR/qemu-$arch")
    else
        # 使用同仓库已发布的 QEMU User，避免发行版的模拟器缺少目标指令。
        url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/releases/download/latest-qemu"
        archive=qemu-linux-x86_64.tar.xz
        curl -fsSL --retry 3 "$url/SHA256SUMS.txt" -o qemu-sums.txt
        download "$url/$archive" "$archive"
        awk -v name="$archive" '$2 == name' qemu-sums.txt | sha256sum --check --strict -
        tar -xJf "$archive" "qemu-linux-x86_64/bin/qemu-$arch"
        runner=("$PWD/qemu-linux-x86_64/bin/qemu-$arch")
    fi
fi

# 切换到空目录运行，确保没有依赖源码树或调用者目录中的快照、ICU 数据。
script='const x = JSON.parse("{\"n\":42}"); const s = new Intl.NumberFormat("en-US").format(1234); (typeof print === "function" ? print : console.log)(x.n + ":" + s)'
result=$(cd "$RUNNER_TEMP" && timeout 120 "${runner[@]}" "$bin/$program" -e "$script")
[[ "$result" == "42:1,234" ]] || error "$target $program 运行结果异常: $result"
ok "$target $program 静态运行测试通过"
tar -czf "part-$runtime-$target.tar.gz" -C "$stage" usr manifests licenses
