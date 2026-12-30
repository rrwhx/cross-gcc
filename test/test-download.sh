#!/usr/bin/env bash
# 用本地 curl 替身验证镜像选择与归档缓存，不访问网络。
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source ./lib.sh
unset CN MIRROR LOCATION DOWNLOAD_TIMEOUT
export DOWNLOAD_RETRIES=1
tmp=$(mktemp -d "${TMPDIR:-/tmp}/cross-gcc-download.XXXXXXXX")
trap 'assert_safe_to_delete "$tmp"; rm -rf -- "$tmp"' EXIT
export TEST_DIR="$tmp" PATH="$tmp:$PATH"
printf 'test\n' > "$tmp/file"
tar -czf "$tmp/good.tar.gz" -C "$tmp" file
cat > "$tmp/curl" <<'EOF'
#!/usr/bin/env bash
set -eu
url="${!#}"
echo "$url" >> "$TEST_DIR/requests"
case "$url" in
    */cdn-cgi/trace) printf 'loc=%s\r\n' "${LOCATION:-US}" ;;
    https://mirrors.tuna.tsinghua.edu.cn/gnu/gcc/) echo 'gcc-9.2.0/ gcc-11.1.0/' ;;
    */gnu/gcc/) echo '无版本信息' ;;
    https://mirrors.bfsu.edu.cn/*) echo '<html>错误页</html>' > "${@: -2:1}" ;;
    https://mirrors.tuna.tsinghua.edu.cn/*) cp "$TEST_DIR/good.tar.gz" "${@: -2:1}" ;;
    *) exit 22 ;;
esac
EOF
chmod +x "$tmp/curl"

./build-toolchain-gcc-batch.sh --help >/dev/null
./build-target-libs.sh --list >/dev/null
./crossbuild/build.py --native --release --static --strip --dry-run > "$tmp/plan"
grep -Eq '^mbw +.*/mbw_[0-9.]+\.orig\.tar\.gz$' "$tmp/plan"
grep -Eq '^sqlite3 +.*/sqlite-autoconf-[0-9]+\.tar\.gz$' "$tmp/plan"
for pkg in strace stress-ng memtester iperf3; do
    grep -Eq "^$pkg +.*static +https://" "$tmp/plan"
    if ./crossbuild/build.py --native --only "$pkg" --shared --dry-run >/dev/null 2>&1; then
        error "$pkg 不应接受动态链接"
    fi
done
[[ ! -e "$tmp/requests" ]]

# 自动探测一次，父子进程共享；手动镜像置顶且不重复。
init_network
[[ "$CN" == 0 ]]
bash -c 'source ./lib.sh; init_network; [[ "$CN" == 0 ]]'
[[ $(wc -l < "$tmp/requests") -eq 1 ]]
urls=()
get_mirrors gnu gcc/ urls
[[ "${urls[0]}" == https://ftp.gnu.org/gnu/gcc/ ]]
MIRROR=mirrors.bfsu.edu.cn get_mirrors gnu gcc/ urls
[[ "${urls[0]}" == https://mirrors.bfsu.edu.cn/gnu/gcc/ && ${#urls[@]} == 4 ]]
for location in CN invalid; do
    unset CN
    LOCATION="$location" init_network
    [[ "$CN" == 1 ]]
done

# 无效页面也要换源，避免将 HTML 错误页当成归档或版本列表。
[[ $(./get-latest-versions.sh --only gcc --shell) == 'export GCC_VER="11.1.0"' ]]
dest="$tmp/pkg.tar.gz"
echo '损坏的缓存' > "$dest"
if download https://invalid.example/pkg.tar.gz "$dest" 2>/dev/null; then exit 1; fi
[[ $(cat "$dest") == '损坏的缓存' ]]
if compgen -G "$dest.part.*" >/dev/null; then error "下载失败后临时文件仍存在"; fi
download_mirrored gnu pkg.tar.gz "$dest"
[[ "$DOWNLOAD_URL" == https://mirrors.tuna.tsinghua.edu.cn/gnu/pkg.tar.gz ]]
cmp "$dest" "$tmp/good.tar.gz"
: > "$tmp/requests"
unset CN
download_mirrored gnu pkg.tar.gz "$dest"
[[ ! -s "$tmp/requests" ]]

# Python 入口在首个包失败后也复用探测结果，并记录实际成功的地址。
python3 -B - "$tmp" <<'PY'
import os, runpy, sys
from pathlib import Path
packages = runpy.run_path("crossbuild/build.py")["PACKAGES"]
env = dict(os.environ, LOCATION="CN")
try:
    packages["jemalloc"].archive_source(env, Path(sys.argv[1]) / "fail.tar.bz2")
except RuntimeError:
    pass
else:
    raise AssertionError("下载失败未返回错误")
assert env["CN"] == "1"
url = packages["zstd"].archive_source(env, Path(sys.argv[1]) / "zstd.tar.gz")
assert url.startswith("https://mirrors.tuna.tsinghua.edu.cn/gentoo/distfiles/")
PY
[[ $(grep -c '/cdn-cgi/trace' "$tmp/requests") -eq 1 ]]
ok "下载测试通过"
