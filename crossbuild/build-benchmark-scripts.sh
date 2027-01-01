#!/usr/bin/env bash
# 架构无关测试包。只收录上游自带输入的用例，运行时由 Python 和 JS 包提供。
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/lib.sh"
downloads="$repo/crossbuild/out/cache/downloads"
out=$PWD
while (( $# )); do
    case $1 in
        --download-dir) require_option_value "$@"; downloads=$2; shift 2 ;;
        --output-dir) require_option_value "$@"; out=$2; shift 2 ;;
        -h|--help)
            echo "用法: build-benchmark-scripts.sh [--download-dir DIR] [--output-dir DIR]"
            echo "打包 Octane、Node.js Benchmark、JetStream 3 子集、pybench 和 PyPerformance 子集。"
            echo "默认复用 crossbuild/out/cache/downloads，在当前目录生成 benchmarks-scripts.tar.gz。"
            exit 0 ;;
        *) error "未知参数: $1" ;;
    esac
done
canonicalize_dirs downloads out
stage=$(mktemp -d "$out/.scripts.XXXXXXXX")
trap 'assert_safe_to_delete "$stage" && rm -rf -- "$stage"' EXIT
root="$stage/benchmarks-scripts"
mkdir -p "$root"/{octane,node,jetstream3,python}
install -m755 "$repo/crossbuild/run-benchmark-scripts.sh" "$root/run.sh"
cp "$repo/crossbuild/BENCHMARKS.md" "$root/README.md"

fetch() {
    local url=$1 name=$2 hash=$3
    download "$url" "$downloads/$name"
    (cd "$downloads" && echo "$hash  $name" | sha256sum --check -)
    printf '%s  %s  %s\n' "$name" "$hash" "$url" >> "$root/VERSIONS.txt"
}

# Node 使用仓库入口。JSC 和 d8 直接使用同一份 lib/octane 下的 run.js。
octane=a627d34e14b214619404e7ed9e94b83fb17adf91
fetch "https://codeload.github.com/dai-shi/benchmark-octane/tar.gz/$octane" "benchmark-octane-$octane.tar.gz" \
    74ab7ba583d3cfab7545359888dbc08abb0585c8dfb34db1a2f02e1147469d45
tar -xzf "$downloads/benchmark-octane-$octane.tar.gz" -C "$root/octane" --strip-components=1

node=node-v26.15.1
fetch "https://nodejs.org/dist/${node#node-}/$node.tar.xz" "$node.tar.xz" \
    d8c56403ffefb6540335541eb03261a3bb107ada6f4f5798b39890f35556e1f7
tar -xJf "$downloads/$node.tar.xz" -C "$root/node" --strip-components=1 \
    "$node/LICENSE" "$node/test/fixtures/wpt/url/resources/urltestdata.json" \
    "$node/benchmark/"{common.js,_http-benchmarkers.js,buffers/buffer-copy.js,es/string-concatenations.js,events/ee-emit.js,path/basename-posix.js,url/whatwg-url-parse.js,zlib/crc32.js}

jet=3ed0cccc7602113e29229b7aba5a8c238522c03a
fetch "https://codeload.github.com/WebKit/JetStream/tar.gz/$jet" "JetStream-$jet.tar.gz" \
    d044292c317bf1361410609e82ab182694c7c3487002039de2dbaacb23680415
tar -xzf "$downloads/JetStream-$jet.tar.gz" -C "$root/jetstream3" --strip-components=1 \
    "JetStream-$jet/"{cli.js,JetStreamDriver.js,LICENSE,utils,workloads/cdjs,workloads/hash-map,workloads/SeaMonster/gaussian-blur.js}

micro=9b0c7a78d5ad32e8169366b1b4b433d00cf072ab
fetch "https://codeload.github.com/vstinner/pymicrobench/tar.gz/$micro" "pymicrobench-$micro.tar.gz" \
    d40e311943dcc1051455815791dcdbe1ce639564a2dbac30ab3c943726e4d670
tar -xzf "$downloads/pymicrobench-$micro.tar.gz" -C "$root/python" --strip-components=1 \
    "pymicrobench-$micro/"{pybench,COPYING,README.rst}

# pyperf 的常规计时可以离线运行，无需安装目标机的 psutil 扩展。
wheels=()
while read -r hash path; do
    fetch "https://files.pythonhosted.org/packages/$path" "${path##*/}" "$hash"
    wheels+=("$downloads/${path##*/}")
done <<'EOF'
11c0034bb29a79796417a6e5a7852ff4814a33cce24aeb6d268676c3a52dfda6 0e/bf/5d947464c2f47408b8ba259ee2bba58cb042404db368efb5a3080e801cb7/pyperf-2.11.0-py3-none-any.whl
4721f391ed90541fddacab5acf947aa0d3dc7d27b2e1e8eda2be8970586c3274 b7/ce/149a00dd41f10bc29e5921b496af8b574d8413afcd5e30dfa0ed46c2cc5e/six-1.17.0-py2.py3-none-any.whl
94068ac2935b6952ccb5e8a302eb9cebc26e82454494bef6e53822738adf0049 39/fc/793a5bf51635d90151c7a4c5ca8aad3fb5eef910321f7bad307314c4a857/pyperformance-1.14.0-py3-none-any.whl
EOF
python3 -B - "$root/python" "${wheels[@]}" <<'PYTHON'
from pathlib import Path
import sys
import zipfile

out = Path(sys.argv[1])
for wheel in sys.argv[2:]:
    with zipfile.ZipFile(wheel) as z:
        for name in z.namelist():
            if name.startswith(("pyperf/", "pyperf-", "six-", "pyperformance-")) or name == "six.py":
                z.extract(name, out)
        if Path(wheel).name.startswith("pyperformance-"):
            for test in ("nbody", "richards", "fannkuch", "nqueens", "spectral_norm"):
                src = f"pyperformance/data-files/benchmarks/bm_{test}/run_benchmark.py"
                (out / f"{test}.py").write_bytes(z.read(src))
PYTHON
tar -czf "$stage/benchmarks-scripts.tar.gz" -C "$stage" benchmarks-scripts
mv -f "$stage/benchmarks-scripts.tar.gz" "$out/"
ok "已生成 $out/benchmarks-scripts.tar.gz"
