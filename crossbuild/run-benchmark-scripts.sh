#!/bin/sh
# 在目标机使用 PATH 中的运行时，所有测试输入都来自随包的上游用例。
set -eu
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# d8 通过 argv[0] 查找相邻的 ICU 和快照文件，切换目录前先解析绝对路径。
engine_path() {
    file=$(command -v "$1") || { echo "请将 $1 所在目录加入 PATH" >&2; return 1; }
    realpath "$file"
}

suite=${1:---help}
if [ "$#" -gt 0 ]; then shift; fi
case "$suite" in
    octane)
        engine=${1:-node}
        case "$engine" in
            node) work="$dir/octane" ;;
            d8|jsc) work="$dir/octane/lib/octane" ;;
            *) echo "Octane 支持 node、jsc、d8" >&2; exit 2 ;;
        esac
        [ "$#" -le 1 ] || exit 2
        # 上游某项失败时可能仍返回零，必须有最终总分。
        bin=$(engine_path "$engine")
        cd "$work"
        result=$("$bin" run.js) || { printf '%s\n' "$result" >&2; exit 1; }
        printf '%s\n' "$result"
        printf '%s\n' "$result" | grep -Eq '^Score \(version 9\): [0-9]+([.][0-9]+)?$' || {
            echo "Octane 未得到完整总分" >&2; exit 1
        } ;;
    node)
        case ${1:-buffers} in
            buffers) file=buffers/buffer-copy ;;
            es) file=es/string-concatenations ;;
            events) file=events/ee-emit ;;
            path) file=path/basename-posix ;;
            url) file=url/whatwg-url-parse ;;
            zlib) file=zlib/crc32 ;;
            *) echo "未知 Node.js 用例: $1" >&2; exit 2 ;;
        esac
        if [ "$#" -gt 0 ]; then shift; fi
        exec node "$dir/node/benchmark/$file.js" "$@" ;;
    jetstream3)
        engine=${1:-d8}
        testname=${2:-hash-map}
        case "$engine" in d8|jsc) ;; *) echo "请使用 d8 或 jsc" >&2; exit 2 ;; esac
        case "$testname" in cdjs|hash-map|gaussian-blur) ;; *) echo "未知 JetStream 用例" >&2; exit 2 ;; esac
        [ "$#" -le 2 ] || exit 2
        echo "JetStream 3 单项测试，仅代表 $testname"
        bin=$(engine_path "$engine")
        cd "$dir/jetstream3"
        exec "$bin" cli.js -- "--test=$testname" --no-prefetch ;;
    pybench|pyperformance)
        export PYTHONPATH="$dir/python" PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1
        if [ "$suite" = pybench ]; then
            script=pybench/pybench
        else
            script=${1:-nbody}
            case "$script" in nbody|richards|fannkuch|nqueens|spectral_norm) ;; *) echo "未知 PyPerformance 用例" >&2; exit 2 ;; esac
            if [ "$#" -gt 0 ]; then shift; fi
        fi
        exec python3 "$dir/python/$script.py" --inherit-environ=PYTHONPATH,PYTHONNOUSERSITE,PYTHONDONTWRITEBYTECODE "$@" ;;
    -h|--help)
        cat <<'EOF'
先将目标机的 JS 和 Python 运行时目录加入 PATH。无需 npm 或 pip。
./run.sh octane [node|jsc|d8]                         完整 Octane 2.0
./run.sh node [buffers|es|events|path|url|zlib] [参数] Node.js 26.15.1 子项
./run.sh jetstream3 [d8|jsc] [hash-map|cdjs|gaussian-blur]
./run.sh pybench [--list | -b 正则] [pyperf 参数]
./run.sh pyperformance [nbody|richards|fannkuch|nqueens|spectral_norm] [pyperf 参数]
EOF
        ;;
    *) echo "未知测试: $suite，请查看 --help" >&2; exit 2 ;;
esac
