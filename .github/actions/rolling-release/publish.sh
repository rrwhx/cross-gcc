#!/usr/bin/env bash
# 同一标签的发布任务由工作流串行执行。单个任务内逐个上传，校验后移动标签、清理旧包。
set -euo pipefail

case "$TAG" in
    # 旧的三个分包仅用于清理，合并包上传并校验通过后再移除。
    latest-qemu)         managed='^qemu-((user|system|utils)-)?linux-[a-z0-9_]+\.tar\.xz$' ;;
    latest-toolchain)    managed='^cross-[a-z0-9_]+-(linux-(gnu|musl)|unknown-elf)\.tar\.xz$' ;;
    latest-programs)     managed='^(benchmarks-scripts\.tar\.gz|benchmarks-(x86_64|aarch64|riscv64)-linux-gnu\.tar|((programs|tools|libs|js|python|python-dynamic)-[a-z0-9_]+-linux-(gnu|musl)|[a-z0-9_]+-programs|[a-z0-9-]+-(x86_64|aarch64|riscv64)-linux-gnu)\.tar\.gz)$' ;;
    # 旧命名仅用于清理已发布的附件。
    latest-images)       managed='^(linux-[a-z0-9_]+-(image|headers|modules)|(linux-(image|headers|modules)|boot)-[a-z0-9_]+)\.tar\.gz$' ;;
    latest-mini-kernels) managed='^(linux-[a-z0-9_]+-image-min|(linux-image-min|boot-min)-[a-z0-9_]+)\.tar\.gz$' ;;
    *) echo "::error::未知的滚动发布标签: $TAG"; exit 1 ;;
esac
[[ "$RELEASE_ID" =~ ^[0-9]+$ ]] || { echo "::error::缺少发布 ID"; exit 1; }

api="repos/$GITHUB_REPOSITORY"
release="$api/releases/$RELEASE_ID"

read_assets() {
    gh api --paginate "$release/assets?per_page=100" | jq -ecs 'add | arrays'
}

uploaded() {
    jq -e --arg name "$1" --arg digest "sha256:$2" \
        'any(.[]; .name == $name and .state == "uploaded" and .digest == $digest)' \
        <<< "$assets" >/dev/null
}

upload_asset() {
    local file=$1 hash=$2 attempt=0
    until uploaded "$file" "$hash"; do
        # 失败的请求也可能已生效。延迟复查后仍不匹配，才允许再次覆盖。
        if (( attempt > 0 )); then
            sleep "$((attempt * 3))"
            assets=$(read_assets)
            uploaded "$file" "$hash" && break
        fi
        if (( attempt == 3 )); then
            echo "::error::$TAG 的 $file 未上传或 SHA256 不符"
            exit 1
        fi
        if ! jq -e --arg name "$file" \
            'all(.[]; .name != $name or .uploader.login == "github-actions[bot]")' \
            <<< "$assets" >/dev/null; then
            echo "::error::拒绝覆盖手动上传的同名附件 $file"
            exit 1
        fi
        (( ++attempt ))
        echo "上传 $file（第 $attempt 次）"
        gh release upload "$TAG" "$file" --repo "$GITHUB_REPOSITORY" --clobber \
            || echo "::warning::上传结果待确认 $file"
        assets=$(read_assets)
    done
    echo "已校验 $file"
}

# 使用创建 Release 前生成的清单，先发布归档，再发布版本说明和校验清单。
bash ./release-checksums.sh verify
cd release
expected=$(cat SHA256SUMS.txt; sha256sum -- SHA256SUMS.txt)
tag=$(gh api "$release" --jq '.tag_name')
[[ $tag == "$TAG" ]] || { echo "::error::发布 ID $RELEASE_ID 与标签 $TAG 不匹配"; exit 1; }
assets=$(read_assets)
while read -r hash file; do
    upload_asset "$file" "$hash" </dev/null
done <<< "$expected"

# 在同一份最新的远端清单上复核所有附件，避免把漏传的包当成过期附件。
assets=$(read_assets)
while read -r hash file; do
    uploaded "$file" "$hash" || { echo "::error::$TAG 的 $file 未上传或 SHA256 不符"; exit 1; }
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
