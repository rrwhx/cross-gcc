#!/usr/bin/env bash
# 串行替换 Programs 附件，任何结果不明确的请求都先复查再重试。
set -euo pipefail

[[ ${TAG:-} == latest-programs && ${RELEASE_ID:-} =~ ^[0-9]+$ ]] || exit 1
cd release
packages=(*.tar.gz *.tar)
for file in "${packages[@]}" VERSIONS.txt; do
    [[ -s "$file" ]] || { echo "::error::缺少发布文件或文件为空: $file"; exit 1; }
done
sha256sum -- "${packages[@]}" VERSIONS.txt > SHA256SUMS.txt

read_assets() {
    gh api --paginate "repos/$GITHUB_REPOSITORY/releases/$RELEASE_ID/assets?per_page=100" | jq -cs 'add'
}

uploaded() {
    jq -e --arg name "$file" --arg digest "$digest" \
        'any(.[]; .name == $name and .state == "uploaded" and .digest == $digest)' \
        <<< "$assets" >/dev/null
}

assets=$(read_assets)
# 所有归档通过校验后才发布清单，最后由 rolling-release/finalize.sh 复核全部文件并移动标签。
for file in "${packages[@]}" VERSIONS.txt SHA256SUMS.txt; do
    hash=$(sha256sum -- "$file")
    digest="sha256:${hash%% *}"
    attempt=0
    until uploaded; do
        if (( attempt > 0 )); then
            sleep "$((attempt * 3))"
            assets=$(read_assets)
            uploaded && break
        fi
        if (( attempt == 3 )); then
            echo "::error::远端附件缺失或摘要不一致: $file"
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
done
