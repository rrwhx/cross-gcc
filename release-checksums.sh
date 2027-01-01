#!/usr/bin/env bash
# 供本地和 CI 共用，仅处理一个目录中的发布包和版本说明。
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

usage() {
    cat <<'EOF'
用法: release-checksums.sh generate|verify [目录]

  generate  为所有 .tar.gz、.tar.xz、.tar 和 VERSIONS.txt 生成 SHA256SUMS.txt
  verify    离线核对完整清单，缺包、多包或内容变化均报错，不改写文件
  -h, --help  显示帮助

目录默认为 release/。校验已下载的发布包时请保留原始清单，直接使用 verify。
EOF
}

case ${1:-} in
    -h|--help) usage; exit 0 ;;
    generate|verify) ;;
    *) usage >&2; exit 2 ;;
esac
(( $# <= 2 )) || error "只能指定一个发布目录"
cd -- "${2:-release}"
export LC_ALL=C
shopt -s nullglob
packages=(*.tar.gz *.tar.xz *.tar)
(( ${#packages[@]} )) || error "没有待校验的发布包"
files=("${packages[@]}" VERSIONS.txt)
for file in "${files[@]}"; do
    [[ $file =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.+-]*$ ]] || error "不支持的发布文件名: $file"
    [[ -f $file && ! -L $file && -s $file ]] || error "发布文件缺失、为空或不是普通文件: $file"
done

if [[ $1 == generate ]]; then
    tmp=$(mktemp .SHA256SUMS.txt.XXXXXXXX)
    trap 'rm -f -- "$tmp"' EXIT
    sha256sum -- "${files[@]}" > "$tmp"
    chmod 644 "$tmp"
    mv -fT -- "$tmp" SHA256SUMS.txt
    ok "已生成 $PWD/SHA256SUMS.txt"
else
    [[ -f SHA256SUMS.txt && -s SHA256SUMS.txt ]] || error "缺少校验清单或清单为空"
    # 按文件名比较，允许清单排序不同，也不会根据外部清单读取目录之外的文件。
    sha256sum -- "${files[@]}" | sort -k2 | diff -u <(sort -k2 SHA256SUMS.txt) - \
        || error "发布文件与 SHA256SUMS.txt 不一致"
    ok "已校验 ${#packages[@]} 个发布包和 VERSIONS.txt"
fi
