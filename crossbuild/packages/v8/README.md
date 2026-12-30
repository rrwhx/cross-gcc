# V8 (d8)

在仓库根目录运行。省略目标时沿用 RISC-V 64 默认值。本机 Linux 构建使用 `--native`。

```bash
./crossbuild/build.py --only v8 --native --static --strip -j32
./crossbuild/build.py --only v8 --target x86_64-linux-gnu --static --strip -j32
./crossbuild/build.py --only v8 --target aarch64-linux-gnu --static --strip -j32
./crossbuild/build.py --only v8 --target riscv64-linux-gnu --static --strip -j32
./crossbuild/build.py --only v8 --toolchain riscv64-gcc16 --strip -j32
./crossbuild/build.py --only v8 --target riscv64-linux-gnu --toolchain-dir /opt/sdk --strip -j32
```

| Linux 目标 | GN CPU | Chromium sysroot | 源码内构建目录 |
|---|---|---|---|
| x86_64-linux-gnu | x64 | amd64 | out/x64-static |
| aarch64-linux-gnu | arm64 | arm64 | out/arm64-static |
| riscv64-linux-gnu | riscv64 | riscv64 | out/rv64-static |

三个目标共享固定版本的源码和 V8 内置 Clang、LLD。显式指定 `--toolchain` 时，按[通用规则](../../README.md)推导目标，并使用指定的 GCC 定位静态运行库。JSON 中的 `llvm` 不替换内置编译器。运行库配置单独生成 GN 构建目录，编译前用目标 sysroot 试链接。日志和清单分别记录编译器、运行库路径及 GCC 版本。

未指定工具链目录或命名配置时，使用目标三元组对应的 GCC 查找 glibc、启动文件和 GCC 静态运行库，优先查找系统路径，再查找 PATH。本机还可回退到 gcc。在 Ubuntu x86-64 上可安装 `build-essential`、`gcc-aarch64-linux-gnu`、`libc6-dev-arm64-cross`、`gcc-riscv64-linux-gnu` 和 `libc6-dev-riscv64-cross`。首次构建各目标时需下载对应的 Chromium sysroot。

可用 `--v8-root /path/to/v8` 复用已有源码，要求同级存在固定版本的 depot_tools，源码已应用当前补丁。构建清单记录实际 GN 参数。部署时请一并复制安装目录 `usr/bin/` 下的 `d8`、`icudtl.dat` 和 `snapshot_blob.bin`。`--strip` 只精简安装副本。

构建默认保留调试符号。磁盘有限时可设置 `V8_SYMBOL_LEVEL=0`，此时使用独立的构建目录。

## 手动复现 RISC-V 构建

#### source
在空目录中准备 v8-static.patch，网络需要代理时先设置环境变量。可从本目录复制补丁。已有相同版本且已应用补丁时，直接从下一节开始。

```bash
set -e
test -f v8-static.patch
git clone https://chromium.googlesource.com/chromium/tools/depot_tools.git
git -C depot_tools checkout f16280dcfa3b87960a46ddd57f019f0f6a66c683
export PATH="$PWD/depot_tools:$PATH" DEPOT_TOOLS_UPDATE=0
"$PWD/depot_tools/ensure_bootstrap"
gclient config --name=v8 https://chromium.googlesource.com/v8/v8.git
gclient sync --no-history --revision v8@cd8e6b4aaf8c25483dcc0e1163062c6e538f6d2e
git -C v8 apply ../v8-static.patch
```

#### riscv static
在 v8 和 depot_tools 的父目录执行。补丁新增的 v8_d8_static 只作用于 Linux 目标平台的 d8，宿主工具保持默认链接方式。编译使用 Chromium sysroot，静态链接使用系统交叉工具链的 glibc 和 GCC 运行库。以下路径对应 Ubuntu 的 libc6-dev-riscv64-cross 和 libgcc-11-dev-riscv64-cross。

```bash
set -e
export PATH="$PWD/depot_tools:$PATH" DEPOT_TOOLS_UPDATE=0
test -f /usr/riscv64-linux-gnu/lib/libc.a
test -f /usr/lib/gcc-cross/riscv64-linux-gnu/11/libgcc_eh.a
cd v8
python3 build/linux/sysroot_scripts/install-sysroot.py --arch=riscv64
mkdir -p out/rv64-static
cat > out/rv64-static/args.gn <<'GN'
is_debug = false
dcheck_always_on = false
is_component_build = false
target_cpu = "riscv64"
v8_target_cpu = "riscv64"
enable_profiling = true
symbol_level = 2
use_debug_fission = false
v8_enable_disassembler = true
v8_code_comments = true
v8_enable_i18n_support = true
v8_enable_temporal_support = false
v8_enable_pointer_compression = true
v8_enable_sandbox = true
v8_enable_partition_alloc = false
use_remoteexec = false
v8_d8_static_gcc_dir = "/usr/lib/gcc-cross/riscv64-linux-gnu/11"
v8_d8_static = true
v8_d8_static_lib_dir = "/usr/riscv64-linux-gnu/lib"
GN
buildtools/linux64/gn gen out/rv64-static --fail-on-unused-args
third_party/ninja/ninja -C out/rv64-static -j 48 d8
```

#### test
在 v8 目录执行。静态 ELF 应无 INTERP 和 NEEDED，QEMU 无需指定 -L。

```bash
file out/rv64-static/d8
readelf -lW out/rv64-static/d8 | grep INTERP || true
readelf -d out/rv64-static/d8
qemu-riscv64 out/rv64-static/d8 -e 'print(version()); print(JSON.parse("{\"n\":42}").n)'
```

#### package
保留原始 d8 的调试符号。部署时将 ICU 数据和快照放在精简版 d8 旁边。

```bash
mkdir -p d8-riscv64-static
third_party/llvm-build/Release+Asserts/bin/llvm-strip -o d8-riscv64-static/d8 out/rv64-static/d8
cp out/rv64-static/{icudtl.dat,snapshot_blob.bin} d8-riscv64-static/
(cd d8-riscv64-static && sha256sum d8 icudtl.dat snapshot_blob.bin > SHA256SUMS)
tar -czf d8-riscv64-static.tar.gz d8-riscv64-static
```
