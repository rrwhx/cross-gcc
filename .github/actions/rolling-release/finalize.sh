#!/usr/bin/env bash
# 同一标签的发布任务由工作流串行执行。仅在所有附件校验通过后移动标签、清理旧包。
set -euo pipefail

case "$TAG" in
    # 旧的三个分包仅用于清理，合并包上传并校验通过后再移除。
    latest-qemu)         managed='^qemu-((user|system|utils)-)?linux-[a-z0-9_]+\.tar\.xz$' ;;
    latest-toolchain)    managed='^cross-[a-z0-9_]+-(linux-(gnu|musl)|unknown-elf)\.tar\.xz$' ;;
    latest-programs)     managed='^(benchmarks-(x86_64|aarch64|riscv64)-linux-gnu\.tar|((programs|js|python|python-dynamic)-[a-z0-9_]+-linux-(gnu|musl)|[a-z0-9_]+-programs|[a-z0-9-]+-(x86_64|aarch64|riscv64)-linux-gnu)\.tar\.gz)$' ;;
    # 旧命名仅用于清理已发布的附件。
    latest-images)       managed='^(linux-[a-z0-9_]+-(image|headers|modules)|(linux-(image|headers|modules)|boot)-[a-z0-9_]+)\.tar\.gz$' ;;
    latest-mini-kernels) managed='^(linux-[a-z0-9_]+-image-min|(linux-image-min|boot-min)-[a-z0-9_]+)\.tar\.gz$' ;;
    *) echo "::error::未知的滚动发布标签: $TAG"; exit 1 ;;
esac
[[ "$RELEASE_ID" =~ ^[0-9]+$ ]] || { echo "::error::缺少发布 ID"; exit 1; }

api="repos/$GITHUB_REPOSITORY"
cd release
# 使用上传前生成的完整清单，不能把漏传的包当成过期附件。
sha256sum --check --strict SHA256SUMS.txt
expected=$(cat SHA256SUMS.txt; sha256sum -- SHA256SUMS.txt)
assets=$(gh api --paginate "$api/releases/$RELEASE_ID/assets?per_page=100" | jq -cs 'add')
while read -r hash file; do
    jq -e --arg name "$file" --arg digest "sha256:$hash" \
        'any(.[]; .name == $name and .state == "uploaded" and .digest == $digest)' \
        <<< "$assets" >/dev/null || { echo "::error::$TAG 的 $file 未上传或 SHA256 不符"; exit 1; }
done <<< "$expected"

# 更新已有 Release 不会同步移动 Git 标签。只允许更新上面列出的滚动标签。
sha=$(gh api --method PATCH "$api/git/refs/tags/$TAG" -f sha="$GITHUB_SHA" -F force=true --jq '.object.sha')
[[ "$sha" == "$GITHUB_SHA" ]] || { echo "::error::$TAG 未指向构建提交"; exit 1; }

# 仅清理本类发布中由 Actions 上传、且本次已不再生成的包。保留手动附件。
previous=$(jq -r '.[] | select(.uploader.login == "github-actions[bot]") | [.id, .name] | @tsv' <<< "$assets")
while IFS=$'\t' read -r id name; do
    [[ "$name" =~ $managed && ! -e "$name" ]] || continue
    echo "清理 $TAG 的过期附件: $name"
    gh api --method DELETE "$api/releases/assets/$id"
done <<< "$previous"
