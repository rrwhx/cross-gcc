## Cross GCC / LLVM 交叉编译工具链构建套件

从源码构建完整的交叉编译工具链，支持多架构、多 C 库组合。

### 支持的目标

- **架构**：`aarch64` · `loongarch64` · `riscv32` · `riscv64` · `i686` · `x86_64` · `mips` · `mipsel` · `mips64` · `mips64el` · `arm`
- **C 库**：**glibc** · **musl** · **newlib**（bare-metal ELF）
- **LLVM/Clang**：支持自动下载或 git 最新版

32 位 x86 工具链使用 `--arch i686`，目标为 `i686-linux-gnu`、`i686-linux-musl` 或
`i686-unknown-elf`。GCC 区分 `i386`、`i486`、`i586` 和 `i686` 的指令集基线，
仓库不会把较老的 CPU 目标自动改成 `i686`。QEMU 构建和工具链测试将这四种名称
映射到同一套 `qemu-system-i386` 和 `qemu-i386`，编译器前缀和 sysroot 仍使用原目标三元组。

---

### 文件说明

| 文件 | 用途 |
|------|------|
| `build-toolchain-gcc.sh` | 核心脚本：构建 GCC + binutils + glibc/musl 工具链 |
| `build-toolchain-elf.sh` | 构建 GCC + binutils + newlib（bare-metal ELF）工具链 |
| `build-toolchain-llvm.sh` | 构建 LLVM/Clang 交叉编译器（支持自动下载源码） |
| `build-native-gcc.sh` | 构建本机 GCC/binutils 工具链 |
| `build-native-llvm.sh` | 构建本机 LLVM/Clang 工具链 |
| `build-target-libs.sh` | 交叉编译目标平台第三方库（zlib, zstd, lz4, snappy, jemalloc 等） |
| `crossbuild/build.py` | 按包配方构建目标平台或本机的第三方库和程序 |
| [`crossbuild/build-programs.sh`](crossbuild/build-programs.sh) | 构建一次并分别打包命令行工具和开发库 |
| [`crossbuild/build-python.sh`、`build-js.sh`](crossbuild/README.md#本地打包) | 构建 Python 和 JavaScript 运行时 |
| [`crossbuild/build-benchmarks.sh`、`build-benchmark-scripts.sh`](crossbuild/BENCHMARKS.md) | 打包原生测试和架构无关的脚本测试 |
| [`prepare-toolchain.sh`](prepare-toolchain.sh) | 下载、解压工具链，或检查本机已有编译器 |
| [`build-kernel-packages.sh`](build-kernel-packages.sh) | 一次构建标准和最小内核的四个发布包 |
| [`build-qemu-package.sh`](build-qemu-package.sh) | 按 CI 配置构建、验证并打包静态 QEMU |
| `build-busybox.sh` | 交叉编译 BusyBox 并生成 initramfs |
| `build-kernel.sh` | 构建标准内核或通过 `--mini` 构建最小镜像，可导出标准内核的模块开发环境 |
| [`configs/kernel/`](configs/kernel/) | 标准和最小内核的配置规则，随构建应用于当前 Linux 源码 |
| `build-toolchain-gcc-batch.sh` | 批量构建多架构 × 多 libc 组合 |
| `lib.sh` | 公共函数库（加载下载函数、Git 源码管理、日志、构建辅助） |
| `mirrors.sh`、`download.sh` | 组件镜像列表、区域探测、下载和重试 |
| `install-prerequisites.sh` | 安装系统级构建依赖（Homebrew/apt/dnf/pacman） |
| `install-flex-bison.sh` | 从源码编译安装 flex + bison + texinfo |
| `prepare-gcc.sh` | GCC 源码预处理（下载 gmp/mpfr/mpc/isl 等依赖） |
| [`download-releases.py`](download-releases.py) | 按发布标签、架构、包名或文件名下载 GitHub Release 附件 |
| [`release-checksums.sh`](release-checksums.sh) | 离线生成或核对发布目录的 SHA256 校验清单 |
| `get-latest-versions.sh` | 获取各组件最新发布版本号 |
| `env-macos.sh` | macOS 环境适配封装（自动设置 GNU 工具路径） |
| `build-toolchain-llvm-batch.sh` | 批量构建单版本 × 多架构 LLVM 工具链 |
| `run-build-presets.sh` | 执行原生及多版本交叉 GCC/LLVM 构建配方 |
| `test-toolchain.sh` | 工具链冒烟测试：编译 C/C++/Fortran 并经 qemu-user 运行 |
| `test/test-programs.sh` | 检查 Programs 安装树，测试压缩工具与 mbw |
| `test/test-crossbuild.sh` | 实编译并运行指定版本的 zlib 和默认静态 jemalloc 链接测试 |
| `test/test-qemu-package.sh` | 检查已解压的 QEMU 包、固件、SLIRP 网络和磁盘读写 |
| `test/test-qemu-run.sh` | QEMU 系统模拟冒烟测试：启动内核 + initramfs |
| `test/test-kernel-packages.sh` | 测试两种启动包、模块依赖及外部模块的编译、加载和卸载 |
| `build-qemu.sh` | 从源码构建 QEMU（系统模拟 + 用户态模拟），供测试脚本使用 |

组件默认版本见 [`versions.env`](versions.env)。[`run-build-presets.sh`](run-build-presets.sh) 单独指定各配方的版本和目标架构，
按 GCC、LLVM 分组，每组先构建原生工具链，再构建交叉工具链。

各配方使用独立的工作目录，共享下载缓存。
`--work-dir DIR` 指定各配方工作目录的父目录，LLVM 使用的 GCC 工具链路径也随之调整。
`--download-dir DIR` 指定共享下载目录，默认为启动目录下的 `downloads/`，相对路径以启动目录为基准。

原生及交叉 LLVM 配方均自动设置默认并发：编译按 6 GiB/任务、链接按 10 GiB/任务估算，向下取整后限制在 1 到 CPU 逻辑核数之间。
手动设置优先于自动值，且不受内存或 CPU 上限截断：编译读取 `JOBS`，命令行 `-j/--jobs` 优先；链接通过 `LLVM_LINK_JOBS` 设置。
runtimes 子构建默认取编译和链接并发的较小值，可用 `CMAKE_BUILD_PARALLEL_LEVEL` 覆盖；安装阶段也遵循编译并发设置。

---

### 快速开始

#### 1. 安装系统依赖

```bash
./install-prerequisites.sh

# 无 root 权限时，从源码编译 flex/bison/texinfo 到 $HOME/.local
./install-flex-bison.sh
```

#### 2. 构建 GCC 工具链

```bash
# glibc 工具链
./build-toolchain-gcc.sh --arch aarch64 --libc glibc

# musl 工具链
./build-toolchain-gcc.sh --arch riscv64 --libc musl

# bare-metal ELF 工具链 (newlib)
./build-toolchain-elf.sh --arch riscv64

# 使用 git 最新开发版，每次构建同步远端
./build-toolchain-gcc.sh --arch riscv64 --libc glibc --gcc-ver git

# 同时编译 gdb (默认不编译, 需 binutils 使用 git 源)
./build-toolchain-gcc.sh --arch riscv64 --libc glibc --binutils-ver git --enable-gdb

# 全新构建（清除旧 build/log/install 目录）
./build-toolchain-gcc.sh --arch aarch64 --libc glibc --fresh

# 批量构建
./build-toolchain-gcc-batch.sh --arch aarch64,riscv64,x86_64 --libc glibc
```

#### 3. 构建 LLVM/Clang

```bash
# 自动下载并构建默认版本的 LLVM（需先有目标架构的 GCC 工具链）
./build-toolchain-llvm.sh \
    --arch aarch64 \
    --target-sysroot ./cross-aarch64-linux-gnu/aarch64-linux-gnu \
    --toolchain-dir ./cross-aarch64-linux-gnu

# 使用 Git 默认分支
./build-toolchain-llvm.sh --arch riscv64 --llvm-ver git \
    --target-sysroot ./cross-riscv64-linux-gnu/riscv64-linux-gnu \
    --toolchain-dir ./cross-riscv64-linux-gnu

# 批量构建多个架构，显式传入仓库的默认版本
source ./versions.env
./build-toolchain-llvm-batch.sh --llvm-ver "$LLVM_VER" -a riscv64,aarch64 \
    --toolchain-dir './cross-{ARCH}-linux-gnu' --work-dir ./llvm
```

批量构建必须指定 `--llvm-ver` 和 `--toolchain-dir`。每次只接受一个版本，
构建多个版本时请分别调用，并为每个版本指定独立的 `--work-dir`。

#### 4. 交叉编译 BusyBox 与 Linux 内核

```bash
# BusyBox (生成 initramfs)
./build-busybox.sh --arch riscv64 \
    --toolchain-dir ./cross-riscv64-linux-gnu --target riscv64-linux-gnu

# BusyBox 使用 Git 默认分支
./build-busybox.sh --arch riscv64 --busybox-ver git \
    --cross-compile ./cross-riscv64-linux-gnu/bin/riscv64-linux-gnu-

# 同时编译 CoreMark 性能测试程序 (git master, 自带 Makefile, 静态链接)
# 打包为 initramfs 内 /root/coremark, 并输出 coremark-<arch> 独立产物
./build-busybox.sh --arch riscv64 --coremark \
    --cross-compile ./cross-riscv64-linux-gnu/bin/riscv64-linux-gnu-

# 打包额外文件/目录到 initramfs (可多次指定, 默认放入 /root/)
./build-busybox.sh --arch riscv64 --coremark \
    --cross-compile ./cross-riscv64-linux-gnu/bin/riscv64-linux-gnu- \
    --add-file ./my-bench:/root/my-bench

# Linux 内核
./build-kernel.sh --arch riscv64 \
    --toolchain-dir ./cross-riscv64-linux-gnu --target riscv64-linux-gnu

# 32 位 x86 标准内核、模块和外部模块开发环境
./build-kernel.sh --arch i686 --with-headers \
    --toolchain-dir ./cross-i686-linux-gnu --target i686-linux-gnu

# Linux 内核使用 Git 默认分支
./build-kernel.sh --arch riscv64 --linux-ver git \
    --cross-compile ./cross-riscv64-linux-gnu/bin/riscv64-linux-gnu-

# 按当前 Linux 源码生成最小配置并构建，输出到 kernel-min-riscv64/
./build-kernel.sh --arch riscv64 --mini --cross-compile riscv64-linux-gnu-

# 只生成配置，输出 config 和 defconfig。去掉 --mini 即生成标准配置
./build-kernel.sh --arch riscv64 --mini --config-only \
    --cross-compile riscv64-linux-gnu- --output ./config-riscv64

# 只构建启动需要的镜像和调试文件
./build-kernel.sh --arch riscv64 --image-only --output ./kernel-riscv64 \
    --toolchain-dir ./cross-riscv64-linux-gnu --target riscv64-linux-gnu

# 同时构建启动镜像、内核模块和外部模块开发环境
./build-kernel.sh --arch riscv64 --with-headers --output ./linux-riscv64 \
    --toolchain-dir ./cross-riscv64-linux-gnu --target riscv64-linux-gnu
```

默认完整构建，按配置安装模块。`--image-only` 仅构建指定镜像和调试文件，与 `--with-headers` 互斥。
`--with-headers` 需要 `CONFIG_MODULES=y`、内核脚本 `scripts/package/install-extmod-build` 和尚无 `build/` 子目录的输出目录。
该模式导出 `build/` 并安装未压缩的 `.ko`，方便 BusyBox 解析依赖。请安装 `kmod` 生成依赖索引。

#### 5. 交叉编译第三方库

```bash
./build-target-libs.sh \
    --target aarch64-linux-gnu \
    --toolchain-dir ./cross-aarch64-linux-gnu

# 列出可用库（无需指定工具链）
./build-target-libs.sh --list

# 仅编译 / 跳过指定库
./build-target-libs.sh --target riscv64-linux-gnu \
    --toolchain-dir ./cross-riscv64-linux-gnu \
    --only zlib --only zstd
```

#### 6. 构建静态程序发布包的安装树

单包构建、工具链配置和 V8 的用法见 [crossbuild](crossbuild/README.md)。

```bash
target=riscv64-linux-gnu
# 生成 tools 和 libs 两个压缩包
./crossbuild/build-programs.sh --target "$target" --toolchain "./cross-$target"

# 只需完整安装树时，直接调用构建入口
./crossbuild/build.py --release --static --strip \
    --target "$target" --toolchain "./cross-$target" \
    --install-dir "./staging-$target" --manifest "manifests/$target.json"
```

`--release --static` 构建默认发布集，完整列表见 `./crossbuild/build.py --list`。要单独构建某些包，可将 `--release` 替换为 `mbw sqlite3 zstd`。
`--strip` 使用目标工具链的 strip 处理本次安装在 `bin/` 和 `sbin/` 下的 ELF 程序，
保留静态库、脚本和符号链接。清单记录处理后的文件大小和 SHA256。

---

### 通用选项

以下选项在所有 `build-toolchain-*.sh` 脚本中通用：

| 选项 | 说明 |
|------|------|
| `--work-dir` | 工作目录前缀 |
| `--jobs` / `-j` | 并行编译线程数 |
| `--mirror HOST` | 首选镜像站域名，优先于环境变量 `MIRROR` 和自动选择 |
| `--fresh` | 构建前清除已有 build/log/install 目录 |
| `--clean` | 构建后删除构建目录和日志 |
| `--archive` | 构建后打包为 tar.xz 并删除原目录 |
| `--static` | 静态链接工具链自身的可执行文件，可拷贝到同架构其他机器执行 |

`build-kernel.sh`、`build-busybox.sh`、`build-target-libs.sh` 和 `crossbuild/build.py`
同样支持 `--download-dir`、`--build-dir`、`--log-dir`，省略时沿用各入口在工作目录下的默认布局。
目标库脚本用 `--only LIST` 选择项目。`crossbuild/build.py` 默认本机构建，使用空格分隔的 `包名[@版本][=源码]`，自动加入依赖。两者均支持 `--list` 和 `--skip`。
例如 `./crossbuild/build.py zlib@1.3.1 zstd --toolchain riscv64-gcc16 --dry-run`。
显式目录参数的相对路径以启动目录为基准。

编译并发统一按命令行 `-j/--jobs` > `JOBS` 环境变量 > 自动检测的优先级设置。
参数使用 `-j/--jobs` 指定编译并发、`--组件-ver` 指定组件版本，源码、构建、安装等目录使用 `--xxx-dir`。
LLVM 批量入口使用 `--llvm-ver`，工具链目录使用 `--toolchain-dir`（批量入口允许 `{ARCH}` 模板）。
QEMU 使用 `--src-dir`、`--build-dir`、`--install-dir`；flex/bison 安装脚本同样使用 `--install-dir`。
`--src-dir` 的含义由入口对应的源码结构决定：

| 入口 | `--src-dir DIR` 的含义 | 获取源码的行为 |
|------|----------------------|----------------|
| `build-toolchain-gcc.sh`、`build-toolchain-elf.sh`、`build-native-gcc.sh` | 多组件源码的父目录，组件位于 `DIR/gcc-<版本>`、`DIR/binutils-<版本>` 等子目录 | 自动创建父目录，并按各组件版本获取源码；默认与下载目录相同 |
| `prepare-gcc.sh` | GCC 源码树根目录，默认当前目录 | 依赖准备成功后写入 `prereq_done`，后续复用 |
| `build-toolchain-llvm.sh`、`build-native-llvm.sh` | 已有 `llvm-project` 源码树根目录，含 `llvm/` 子目录 | 指定后直接使用该目录，跳过下载和解压 |
| `build-kernel.sh` | 已有 Linux 源码树根目录，含顶层 `Makefile` | 直接使用源码，跳过下载和解压 |
| `build-qemu.sh` | QEMU 源码树根目录，含 `configure` | 缺失时克隆，已有 Git 源码同步 `--ref`，已有非 Git 源码直接使用 |

例如 GCC 使用 `--src-dir ./sources`，LLVM 使用 `--src-dir ./sources/llvm-project`。
源码路径由各脚本自行处理，相对路径以启动目录为基准。

两个 x86 目标均使用 `ARCH=x86`。默认配置由目标决定，`i686` 从 `i386_defconfig` 开始，
`x86_64` 从 `x86_64_defconfig` 开始。自定义 `--defconfig` 的位宽也须与目标一致。

内核和 BusyBox 构建脚本均可使用 `--toolchain-dir DIR --target TRIPLE`，也可使用 `--cross-compile PREFIX`。
`--toolchain-dir` 指含 `bin/<target>-gcc` 的单套工具链根目录，`--target` 与 `--arch` 必须匹配。
标准版和最小版每次都从当前 Linux 源码的架构默认配置开始，分别应用 [标准配置](configs/kernel/standard.sh) 或 [最小配置](configs/kernel/mini.sh)，在各自的构建目录中运行 `olddefconfig` 并校验内建项。显式传 `--defconfig FILE` 时使用自定义配置。
`--mini` 仅构建镜像及调试文件，与 `--defconfig`、`--with-headers` 互斥。默认目录为 `build-kernel-min-<arch>`、`logs-kernel-min-<arch>` 和 `kernel-min-<arch>`，可与标准版并存。
`--config-only` 跳过编译，在输出目录保存完整的 `config` 和精简的 `defconfig`。这两份文件可用于对比 Linux 版本升级前后的配置差异。
QEMU User 优先从指定目录查找，再查找 `PATH`，两处均支持 `qemu-<架构>` 和 `qemu-<架构>-static`。
QEMU 系统测试使用 `--arch riscv64,aarch64` 选择架构。
脚本中的安装根目录统一使用 `INSTALL_DIR`，组件版本使用 `*_VER`，输出路径区分
`OUTPUT_FILE` 与 `OUTPUT_DIR`；上游构建工具的 `--prefix`、`PREFIX` 和 `DESTDIR` 按各自接口传递。

`--static` 只影响工具链自身的 host 可执行文件（`gcc`/`as`/`ld`/`clang`/`lld` 等），
目标侧库（glibc/musl/newlib/libgcc/compiler-rt）仍按原方式构建，不受影响。
构建/日志/安装目录会自动追加 `-static` 后缀，与动态构建互不干扰。
需要 host 提供 `libc.a`、`libstdc++.a`（LLVM 另需 `libz.a`）。
`build-native-gcc.sh`、`build-native-llvm.sh` 与 `build-qemu.sh` 同样支持该选项。

静态构建换取可移植性，代价是失去依赖动态加载的能力：

| 能力 | 动态构建 | `--static` |
|------|----------|-----------|
| `-flto` | 可用 | 可用（走 `lto-wrapper`，不经 ld 插件） |
| `-fuse-linker-plugin` | 可用 | 报错，`liblto_plugin.so` 不生成 |
| GCC 插件 `-fplugin` | 可用 | 报错 `plugin support is disabled` |
| gdb Python 脚本 / TUI | 可用 | 不可用（`--without-python --disable-tui`） |
| LLVM `libclang.so` / `libclang-cpp.so` | 生成 | 不生成（`LLVM_ENABLE_PIC=OFF`），依赖 C API 的工具无法链接 |

`--static` 可与 `--enable-gdb` 同用，但要求 host 提供 `libgmp.a`/`libmpfr.a`（gdb 14+ 依赖 GMP/MPFR）：
DEB 系由 `install-prerequisites.sh` 安装的 `libgmp-dev`/`libmpfr-dev` 本身就含静态库，
RPM 系可能需额外安装 `gmp-static`/`mpfr-static`；交叉 GCC 入口在缺失时直接报错。
`build-native-gcc.sh` 将 GDB 独立作为可选组件：依赖不足、源码获取或构建失败时警告并跳过，
保留已生成的 GDB 日志并继续构建 GCC；binutils/GCC 自身失败仍返回错误。
静态 gdb 会关闭 python/TUI/gdbserver 以保证全静态链接。

发行版不提供静态库时，可用 `./install-flex-bison.sh --with-gmp-mpfr` 从源码编译到 `~/.local`，
之后导出两个变量（缺一不可）：

```bash
export LIBRARY_PATH="$HOME/.local/lib:$LIBRARY_PATH"        # gcc 找 libgmp.a/libmpfr.a
export C_INCLUDE_PATH="$HOME/.local/include:$C_INCLUDE_PATH" # gdb configure 找 gmp.h/mpfr.h
```

此外静态可执行文件中的 `dlopen` 需要运行时存在与链接时同版本的 glibc 共享库，
拷贝到其他机器后不可靠，因此任何插件机制都不应依赖。
需要插件、`libclang` 或链接期 LTO 插件时，请使用动态构建。

### 下载源与重试

源码归档和版本目录按网络出口选择首选源。未设置 `CN` 时，脚本通过 Cloudflare 的
`/cdn-cgi/trace` 读取 `loc`，沿用当前代理环境。探测失败默认国内。批量构建和同一 CI
任务的子进程共用探测结果。也可直接指定区域，跳过探测。

```bash
CN=1 ./build-toolchain-gcc.sh --arch riscv64 --libc glibc   # 国内镜像优先
CN=0 ./crossbuild/build.py zlib zstd          # 上游及海外镜像优先
```

各组件的候选地址集中在 `mirrors.sh`。指定 `--mirror HOST` 或 `MIRROR=HOST` 时，
先按该组件国内首选站的目录结构访问指定站点。下载失败或归档损坏时依次换源，
包括另一区域的候选地址。按归档名复用缓存，临时文件通过归档格式检查后才替换原文件。
`--help`、`--list` 和 `--dry-run` 不探测网络，预览未指定区域时显示国内首选地址。
`crossbuild/build.py` 的构建清单会记录本次下载成功的地址。复用归档或已解压的源码时，
缓存没有历史来源记录，清单中的 `source_url` 显示当前配置的首选地址。

默认连接超时 10 秒（`DOWNLOAD_TIMEOUT`），curl 下载归档连续 30 秒低于 10 KiB/s 时换源。
所有候选地址均失败后等 3 秒再试，默认共 2 轮（`DOWNLOAD_RETRIES`，含首轮）。
版本查询和 Git 联网操作使用相同的重试轮数，Git 仓库地址不随区域自动切换。

### 版本参数 git 格式

版本参数（如 `--gcc-ver`、`--llvm-ver`）支持 `git[:REF]` 格式：

| 格式 | 行为 |
|------|------|
| `git` | 每次获取远端当前默认分支，支持默认分支改名或切换 |
| `git:REF` | 每次获取远端指定分支、标签或完整 `refs/...` 当前指向的提交 |
| `git:SHA` | 使用完整提交 SHA 固定版本，本地已有对象时直接复用 |

已移除更新开关及旧的 `:update` 后缀。原 `git:update` 改为 `git`，
原 `git:REF:update` 改为 `git:REF`；`git:update` 现在按普通引用解析，表示名为 `update` 的分支或标签。

分支与标签同名时，使用 `git:refs/heads/NAME` 或 `git:refs/tags/NAME` 明确选择。
也支持远端公布的其他完整 `refs/...` 引用。提交使用完整的 40 位或 64 位 SHA，
远端必须允许抓取该对象；不支持 `HEAD~1` 等修订表达式。

Git 源码以 detached HEAD 保存，并记录实际提交。缓存用于减少对象传输，命名引用仍每次查询并抓取远端；
联网或抓取失败会报错，不会静默使用旧源码。需要可复现构建或离线复用时，使用本地已有的完整提交 SHA。
旧缓存会校验 Git 工作树和 origin，拒绝冒用其他仓库或不完整的克隆。
切换提交时若有已跟踪的本地修改，构建会停止；未跟踪文件由 Git 的 checkout 冲突保护处理。
同一提交的缓存复用会保留源码补丁。切换版本时请配合 `--fresh` 重建工具链。

同一源码目录的获取操作使用独占锁；异常退出遗留的 `<源码目录>.git-lock`，
应确认没有任务仍在使用后再手动删除。不同 REF 的并行构建请使用独立的源码目录。

`build-qemu.sh` 的 `--ref` 使用相同的引用规则，命名引用默认同步远端；
本地非 Git 源码目录仍可直接使用。
`crossbuild/build.py` 的 recipe 使用 `git_ref`，默认同步命名引用，不再提供额外更新开关；
子模块会按父仓库记录的提交同步，构建清单记录实际 `git_commit`。

源码归档沿用原有下载与源码目录。首次解压到同级临时目录，`tar` 成功后才原子移动到最终目录；
失败会清理临时目录，已有源码目录直接复用，不额外记录来源或计算哈希。

---

### 构建产物

工具链默认安装在 `cross-<TARGET>/` 目录下：

```
cross-aarch64-linux-gnu/
├── toolchain.cmake         # CMake 交叉编译配置
├── bin/                    # 交叉编译工具（gcc, g++, ld, as, ...）
├── lib/                    # 编译器运行时库
├── libexec/                # 编译器内部工具
├── aarch64-linux-gnu/      # 目标 sysroot
│   ├── include/
│   └── lib/
└── share/
```

```bash
export PATH="$(pwd)/cross-aarch64-linux-gnu/bin:$PATH"
aarch64-linux-gnu-gcc -o hello hello.c
```

Linux 和裸机 GCC 交叉工具链均附带 `toolchain.cmake`。配置相对于文件自身定位编译器和 sysroot，
可将整套工具链搬到其他目录。切换工具链时请使用新的 CMake 构建目录。

```bash
cmake -S . -B build-riscv64 \
    -DCMAKE_TOOLCHAIN_FILE="$PWD/cross-riscv64-linux-gnu/toolchain.cmake"
cmake --build build-riscv64
```

Linux 工具链提供 C、C++、汇编和 Fortran 编译器。裸机工具链使用 `Generic`，
配置阶段用静态库探测编译器，最终程序的启动代码和链接脚本由工程指定。
使用 GCC 16.2 的 Fortran 编译器时，请将工具链解压到不含空格的路径，避免找不到预包含文件。

---

### macOS 构建

```bash
./install-prerequisites.sh  # 已安装 Homebrew 和 Xcode Command Line Tools
./env-macos.sh ./build-toolchain-gcc.sh --arch riscv64 --libc glibc
./env-macos.sh ./build-toolchain-gcc-batch.sh --arch aarch64,riscv64 --libc glibc
```

`env-macos.sh` 默认使用 Homebrew GCC 编译主机工具，包括 Linux 头文件工具使用的
`HOSTCC`/`HOSTCXX` 和 glibc 使用的 `BUILD_CC`。macOS 的 `/usr/bin/gcc`
实际是 Apple Clang；仅设置 `CC` 不会覆盖 Kbuild 中的 `HOSTCC = gcc`。
`CC`/`CXX` 及上述变量都可通过环境变量覆盖；`BUILD_CC`/`HOSTCC` 默认跟随
`CC`，`HOSTCXX` 默认跟随 `CXX`。Homebrew GCC 版本可用 `GCC_MAJOR` 指定。
同时指定 `CC` 和 `CXX` 时不要求安装 Homebrew GCC。

其他脚本也应通过 `env-macos.sh` 执行，以使用 Homebrew Bash、Python 和 GNU 工具。
本次 macOS ARM64 检查的范围如下（Linux 目标为 `riscv64-linux-gnu`，newlib 目标为 `riscv64-unknown-elf`）：

| 脚本 | macOS 状态与范围 |
|------|-----------------|
| `build-toolchain-gcc.sh`、`test-toolchain.sh` | glibc 工具链已完成构建；C/C++/Fortran 编译链接测试已通过，使用 `--run-mode none` |
| `build-busybox.sh` | 已实测 BusyBox 1.38.0 静态编译和 cpio 打包；未测试内核启动 |
| `build-target-libs.sh`、`crossbuild/build.py` | 修复 zlib、lz4、zstd 的 Linux 目标系统选择；这三个库已实测。Python 入口另验证静态构建，zstd 使用上游 CMake 的共享库开关；其他包未逐一验证 |
| `build-qemu.sh` | QEMU 11.0.0 的 riscv64 系统模拟已完整构建安装，并验证版本查询、TCG virt 机器初始化；本次未启用 libslirp，未启动 Linux 内核 |
| `install-prerequisites.sh` | 新增 Homebrew 分支，已用替身命令验证，测试不会实际安装软件 |
| `build-toolchain-gcc-batch.sh`、`run-build-presets.sh` | 沿用子脚本的兼容性，未跑完整架构/版本矩阵 |
| `prepare-gcc.sh`、`get-latest-versions.sh`、`install-flex-bison.sh` | GNU 工具由封装脚本提供，本次未做完整联网/构建验证 |
| `build-native-llvm.sh` | LLVM 22.1.8 默认项目、四个后端及运行库已完整构建安装，启用 sanitizer；修复默认 SDK 路径后，清空 SDK 环境的本机 C/C++/Fortran、ASan 编译运行通过，显式覆盖 sysroot 的 RISC-V Linux C/C++ 链接通过 |
| `build-toolchain-llvm.sh` | 修复 Linux 目标运行库的平台选择及 C 编译器工具链路径；LLVM 22.1.8 的 clang/lld/flang、RISC-V compiler-rt/flang-rt 已完整构建安装，C/C++/Fortran 静态和动态链接共 6 项通过，另验证 compiler-rt builtins 链接；未执行目标程序 |
| `build-toolchain-llvm-batch.sh` | 沿用子脚本的兼容性，未跑完整架构/版本矩阵 |
| `build-toolchain-elf.sh` | Binutils 2.47 + GCC 16.2.0 + newlib 4.6.0.20260123 完整构建安装通过；C/C++ 使用 `--specs=nosys.specs` 链接成 RISC-V ELF，未执行裸机程序 |
| `build-native-gcc.sh` | Apple Silicon 实测失败：GNU ar 生成的 Mach-O 静态库触发对齐错误；单独配置原版 GCC 16.2.0 也报不支持 `aarch64-apple-darwin`，需要 Darwin 源码补丁及工具链流程适配 |
| `build-kernel.sh` | 暂不适配：完整内核还需处理主机 ELF 头文件等依赖 |

```bash
# 交叉构建 BusyBox + initramfs
./env-macos.sh ./build-busybox.sh --arch riscv64 \
    --cross-compile ./cross-riscv64-linux-gnu/bin/riscv64-linux-gnu-

# 交叉构建目标库
./env-macos.sh ./build-target-libs.sh --target riscv64-linux-gnu \
    --toolchain-dir ./cross-riscv64-linux-gnu --only zlib --only lz4 --only zstd

# 原生 LLVM：默认项目和后端，包含 Flang 与 sanitizer
LLVM_LINK_JOBS=1 CMAKE_BUILD_PARALLEL_LEVEL=3 CC=clang CXX=clang++ \
    ./env-macos.sh ./build-native-llvm.sh -j 3

# 在 macOS 上运行、默认生成 RISC-V Linux 程序的 LLVM 工具链
LLVM_LINK_JOBS=1 CMAKE_BUILD_PARALLEL_LEVEL=3 CC=clang CXX=clang++ \
    ./env-macos.sh ./build-toolchain-llvm.sh --arch riscv64 \
    --toolchain-dir ./cross-riscv64-linux-gnu \
    --target-sysroot ./cross-riscv64-linux-gnu/riscv64-linux-gnu \
    -j 3

# newlib 裸机工具链
./env-macos.sh ./build-toolchain-elf.sh --arch riscv64 -j 4

# QEMU 系统模拟；--deps 用 Homebrew 安装 QEMU 额外依赖
CC=clang CXX=clang++ ./env-macos.sh ./build-qemu.sh --arch riscv64 --deps

# 不联网、不安装软件的分支回归检查
./env-macos.sh python3 test/test-macos-compat.py
```

QEMU 的 `*-linux-user` 目标需要 Linux 主机，参见
[上游 configure 的主机检查](https://github.com/qemu/qemu/blob/master/configure)。
macOS 可使用系统模拟；`test/test-qemu-run.sh` 需要另行准备 Linux 内核和 initramfs，
本次未验证启动流程。构建 macOS 主机可执行文件时不要使用 `--static`；
交叉编译给 Linux 使用的静态程序（如 BusyBox）不受此限制。
newlib 的 `nosys.specs` 仅提供空系统调用用于链接检查；板级 I/O 需要目标平台实现。

`build-native-llvm.sh` 在 macOS 上使用 `xcrun --sdk macosx --show-sdk-path` 获取
安装后 clang/flang 的默认 SDK，也可在构建时用绝对路径 `SDKROOT` 覆盖。
使用原生 LLVM 交叉编译时，可用 `--sysroot` 显式选择目标系统的 sysroot。
Flang 的部分源文件编译时占用数 GB 内存；16 GB 内存的机器建议从上述并发设置开始，
顺序构建两套 LLVM。`CMAKE_BUILD_PARALLEL_LEVEL` 同时限制运行库子构建的并发。

本机 Homebrew GCC 16.2.0 的配方会应用 Darwin 维护分支的 Apple Silicon 支持补丁，
所以 `brew install gcc` 可用并不意味着本脚本下载的原版 GCC 可以构建同一目标。
`build-native-gcc.sh` 还会优先使用刚安装的 GNU binutils；实测其中的 `ar` 生成的
静态库被 Apple 链接器拒绝（`64-bit mach-o member ... not 8-byte aligned`）。
这两项需要一起处理，超出了仅调整 shell 参数的范围，本次没有引入 GCC 源码补丁。

完整内核还需要在 macOS 上编译、运行 `modpost` 等主机工具。实测 Homebrew
`libelf 0.8.13_1` 的 `pkg-config --cflags libelf` 能提供 `libelf.h`，但没有内核
直接引用的 `elf.h` 和 `byteswap.h`。用临时包装头文件补齐后，`mk_elfconfig`
可以工作，`modpost` 仍缺少 `STT_SPARC_REGISTER`、`R_386_PC32` 和多项 ARM/MIPS
重定位常量。因此不能仅靠增加 include 路径支持完整内核；还需完整 ELF 定义和
主机兼容处理。启用 objtool、BTF 等配置后需要另外验证对应工具及依赖。

---

### 测试

`./test/test-download.sh` 使用本地 curl 替身，离线检查区域选择、镜像回退和下载缓存。

构建产物可通过 QEMU 做冒烟测试：

```bash
# 下载仓库工具链并打印版本。已解压的目录直接复用，更新时请指定新的 --work-dir
./prepare-toolchain.sh --target riscv64-linux-gnu
# 只检查 PATH 中安装的工具链
./prepare-toolchain.sh --target riscv64-linux-gnu --system

# 1) 编译器冒烟测试：编译 C/C++/Fortran 并在 qemu-user 下运行
#    需要 qemu-<arch>（系统包 qemu-user，或用 build-qemu.sh 构建）
./test-toolchain.sh --toolchain-dir ./cross-riscv64-linux-gnu --target riscv64-linux-gnu

# CI 严格模式：缺少选定语言编译器或需要运行的 QEMU 时判定失败
./test-toolchain.sh --toolchain-dir ./cross-riscv64-linux-gnu \
    --target riscv64-linux-gnu --languages c,c++,fortran --strict --check-host-static --check-cmake

# 仅编译（无 qemu 环境）/ 额外测试动态链接与共享库加载
./test-toolchain.sh --toolchain-dir ./cross-aarch64-linux-gnu \
    --target aarch64-linux-gnu --run-mode none
./test-toolchain.sh --toolchain-dir ./cross-aarch64-linux-gnu \
    --target aarch64-linux-gnu --run-mode all --qemu-dir ./qemu-install/bin

# 2) 系统模拟冒烟测试：启动交叉编译的内核 + initramfs
./test/test-qemu-run.sh --arch riscv64,aarch64 --qemu-dir ./qemu-install/bin

# 直接测试单个已解压的启动包
./test/test-qemu-run.sh --arch x86_64 --bundle-dir ./linux-min-x86_64 --qemu-dir /usr/bin

# 共用 BusyBox、CoreMark 和 initramfs，一次生成同架构的四个内核包
./build-kernel-packages.sh --arch riscv64 --toolchain-dir ./cross-riscv64-linux-gnu

# 在四个 tar.gz 包所在目录验证启动和外部模块
./test/test-kernel-packages.sh --arch riscv64 --qemu-dir /usr/bin \
    --cross-compile ./cross-riscv64-linux-gnu/bin/riscv64-linux-gnu-

# 从源码构建 QEMU（当系统未提供所需版本/架构时）
# 默认不安装系统依赖；首次构建可加 --deps 自动装依赖（需 sudo）
./build-qemu.sh --arch aarch64,loongarch64,riscv64,i686,x86_64 --deps
```

`--check-host-static` 要求宿主端编译器、编译后端和 binutils 为静态链接。`--check-cmake` 使用随附的 `toolchain.cmake` 交叉编译一个 C/C++ 静态库。两项默认关闭。
工具链测试的 `--strict` 只要求执行所选模式的测试项。使用 `--run-mode none` 或 `static` 时，主动省略的运行项不算缺失。
系统模拟测试若全部跳过会返回失败。加上 `--strict` 后，任何跳过或缺少内核关机消息的测试都会失败。
批量构建会继续执行后续任务并汇总所有失败，最终只要有失败就返回非零退出码。
Python 构建清单会保留每个请求的成功或失败结果，包括源码获取失败和不支持的构建方式。

---

### CI/CD

四条 GitHub Actions 工作流统一使用 Ubuntu 26.04。工具链测试使用系统 QEMU User 运行各架构的静态程序，包括 LoongArch。

- **`build.yml`** 构建 GCC 交叉编译工具链 `cross-<target>.tar.xz`，经 `test-toolchain.sh` 冒烟测试后发布到 `latest-toolchain`。32 位 x86 使用 `cross-i686-linux-gnu.tar.xz`，静态测试程序由 `qemu-i386` 运行。
- **`build-programs.yml`** 在 `latest-programs` 发布工具、开发库、运行时和测试。同一目标的架构包共用 `programs-<target>/`，可按需组合。
- **`build-kernel-boot-bundles.yml`** 在 Ubuntu 26.04 上构建并测试内核发布包。每个架构的两种内核共用 Linux 源码、BusyBox、CoreMark 和 initramfs。
- **`build-qemu.yml`** 在 Ubuntu 26.04 容器中构建静态 QEMU，将 User、System 和 Utils 合并为一个压缩包发布到 `latest-qemu`。

程序包和内核构建通过 `prepare-toolchain.sh` 优先使用 `latest-toolchain` 的 glibc 工具链，不等待同一提交的新工具链发布。
当发布清单中没有目标附件时，CI 安装 Ubuntu 的 GCC、G++ 和对应架构的 glibc 开发包。网络故障、摘要不符、解压失败或编译器目标不符都会使任务失败。
`VERSIONS.txt` 记录各任务实际使用的工具链来源和版本。V8 继续使用 Chromium 的 Clang 和 sysroot，单独记录静态运行库所用的 GCC。

四条工作流共用 [rolling-release](.github/actions/rolling-release/action.yml)，按标签串行更新 Release，保留固定下载地址。
发布前，CI 先用下载脚本的附件表检查目录中的文件名，有缺失或多余文件时停止。
CI 跳过 SHA256 一致的附件，逐个上传有变化的包，再上传 `VERSIONS.txt` 和 `SHA256SUMS.txt`。上传结果不明确时先复查远端摘要，每个文件最多上传三次。
全部附件复核通过后，CI 将对应的 `latest-*` 标签移到构建提交，再清理本工作流已停发的包。手动上传的附件会保留，同名且内容不同会中止发布。

#### 本地校验发布包

`release-checksums.sh` 使用与 CI 相同的规则，检查指定目录下的 `.tar.gz`、`.tar.xz`、`.tar` 和 `VERSIONS.txt`。省略目录时使用 `release/`。

```bash
# 为自己准备的发布包生成或更新 SHA256SUMS.txt
./release-checksums.sh generate release/

# 离线检查目录是否包含指定标签的整套附件，包括两份清单
./download-releases.py -r latest-qemu --check-dir release/

# 下载完整的一组附件后，直接用原始清单核对文件名和内容
./release-checksums.sh verify downloads/releases/latest-qemu/
```

`verify` 不修改文件。缺包、多包或内容变化都会报错。只下载部分附件时，使用下方下载脚本自带的逐包校验即可。

#### 下载发布包

[`download-releases.py`](download-releases.py) 需要 Python 3.9+ 和 curl。无参数时下载五个滚动标签下当前已发布的全部附件，保存到 `downloads/releases/<标签>/`。建议先查看下载范围。

```bash
./download-releases.py --help
./download-releases.py --list
./download-releases.py -r latest-programs -p tools,libs -a rv64
./download-releases.py -r latest-programs -p js,octane -a x86_64
./download-releases.py -r latest-programs -p python-dynamic -a rv64
./download-releases.py -r latest-programs -p multiload,core-to-core -a x86_64
./download-releases.py -r latest-toolchain -f cross-riscv64-unknown-elf.tar.xz
./download-releases.py -a riscv64 -o ~/archives
```

同类筛选可重复或用逗号分隔，不同筛选条件同时生效。`--file` 选择外层附件，`--package` 也能选择[合集内的测试项目](crossbuild/BENCHMARKS.md)，两者互斥。选择单个项目仍需下载该架构的整个合集，脚本会复用已校验的合集，并按相同的目录结构生成单项 `.tar.gz`。遇到 GitHub API 限流时自动改读发布的 `SHA256SUMS.txt`。

#### 静态 QEMU

[`latest-qemu`](https://github.com/rrwhx/cross-gcc/releases/tag/latest-qemu) 按运行 QEMU 的 Linux 宿主机架构发布。各包包含相同的模拟目标和工具，实际版本见 `VERSIONS.txt`。

| 宿主机 | 下载 | 构建方式 |
|---|---|---|
| x86_64 | [`qemu-linux-x86_64.tar.xz`](https://github.com/rrwhx/cross-gcc/releases/download/latest-qemu/qemu-linux-x86_64.tar.xz) | 原生编译 |
| AArch64 | [`qemu-linux-aarch64.tar.xz`](https://github.com/rrwhx/cross-gcc/releases/download/latest-qemu/qemu-linux-aarch64.tar.xz) | 原生编译 |
| RISC-V 64 | [`qemu-linux-riscv64.tar.xz`](https://github.com/rrwhx/cross-gcc/releases/download/latest-qemu/qemu-linux-riscv64.tar.xz) | 在 x86_64 上交叉编译，使用 QEMU User 冒烟测试 |

| 组件 | 内容 |
|---|---|
| User | 六个 Linux 用户态模拟器，支持 aarch64、i386、loongarch64、riscv32、riscv64 和 x86_64 |
| System | 五个系统模拟器，支持 aarch64、i386、loongarch64、riscv64 和 x86_64，附带启动固件、网卡 ROM 和键盘映射 |
| Utils | `qemu-img`、`qemu-io`、`qemu-nbd` 和 `qemu-storage-daemon` |

动态链接的目标程序仍需目标架构的加载器和运行库。系统模拟器支持 TCG、SLIRP 用户态网络和 9P。静态发布包关闭 Pixman 和 VNC。使用 KVM 还需要宿主机支持并允许访问 `/dev/kvm`。使用 TCG 插件时，请通过 `build-qemu.sh` 构建动态链接版本。

```bash
package="qemu-linux-$(uname -m)"
tar -xJf "$package.tar.xz"
export PATH="$PWD/$package/bin:$PATH"

# 运行用户态程序
./test-toolchain.sh --toolchain-dir ./cross-riscv64-linux-gnu \
    --target riscv64-linux-gnu --qemu-dir "./$package/bin" --strict

# 启动已解压的内核包。移动系统模拟器时请保留 bin/ 与 share/qemu/ 的相对位置。
./linux-min-riscv64/boot.sh 'uname -m'

# 创建并查看磁盘镜像
qemu-img create -f qcow2 disk.qcow2 1G
qemu-img info disk.qcow2
```

按 [.github/workflows/build-qemu.yml](.github/workflows/build-qemu.yml) 准备静态依赖后，在仓库根目录运行以下命令。三个宿主包共用 `versions.env` 中的 `QEMU_REF`。

```bash
# 原生构建并验证，输出到 release/
./build-qemu-package.sh -j 8
# 独立验证已解压的包
./test/test-qemu-package.sh --install-dir ./qemu-linux-x86_64

# 从 x86_64 交叉构建 RISC-V 宿主包，需先在 Ubuntu 26.04 容器配置 Multiarch 和目标开发库
./build-qemu-package.sh --host riscv64 -j 8
```

`build-qemu.sh --arch` 指定模拟目标，上游 configure 参数可在 `--` 后传递。

#### Programs 发布包

[latest-programs](https://github.com/rrwhx/cross-gcc/releases/tag/latest-programs) 使用 Linux 目标三元组，如 `riscv64-linux-gnu`。工具、开发库和两种 Python 均覆盖 x86_64、aarch64、riscv64、i686 和 loongarch64。

同一目标的包可单独使用，也可在同一空目录逐个执行 `tar xf`，自动合并到 `programs-<target>/`。**同一目录只能选择一种 Python**，静态版和动态版会写入相同的解释器和标准库路径。升级或切换版本时请使用新目录，避免旧文件残留。架构无关的 `benchmarks-scripts.tar.gz` 保留独立目录。

| 用途 | 附件 | 包含内容 |
|---|---|---|
| 直接运行 | `tools-<target>.tar.gz` | `usr/bin` 和运行数据，包括 strace、fio、mbw、memtester、stress-ng、CoreMark、iperf3、SQLite、Nginx 和压缩工具 |
| 编译链接 | `libs-<target>.tar.gz` | `usr/include`、`usr/lib` 以及开发元数据，包括 tree-sitter、OpenSSL、SQLite、zlib、zlib-ng、Brotli、LZ4、Snappy、XZ、Zstd 等 |
| Python | `python-<target>.tar.gz`、`python-dynamic-<target>.tar.gz` | 静态或自带 glibc 的动态解释器，均带开发头文件。需要原生扩展时选动态版 |
| JavaScript | `js-<target>.tar.gz` | Node、JSC 和 d8。LoongArch 不含 d8，i686 不发布 JS。保留 d8 相邻的快照和 ICU 数据 |
| 原生测试 | `benchmarks-<target>.tar.gz` | x86_64、aarch64、riscv64 的静态测试，包括 STREAM、SQLite、fio、Redis 和 UnixBench（套件需 Perl）。解压一次后运行 `benchmarks/<项目>/run.sh` |
| 脚本测试 | `benchmarks-scripts.tar.gz` | 各架构共用，包含 Octane、Node.js Benchmark、JetStream 3 子项、pybench 和 PyPerformance 子项 |

各包的清单、版本信息和许可证分别保存在 `manifests/<包名>/` 和 `licenses/<包名>/`。原生测试另在各自的项目目录中保留说明、许可和校验清单。`tools` 与 `libs` 来自同一次构建，使用开发库时可指定 `-I<解压目录>/usr/include -L<解压目录>/usr/lib`。

以下示例在 RISC-V 目标机运行。可以省略不需要的包。

```bash
./download-releases.py -r latest-programs -a rv64 -p tools,libs,js,python,benchmarks,octane
cd downloads/releases/latest-programs
target=riscv64-linux-gnu
for pkg in tools libs js python benchmarks; do
    tar xf "$pkg-$target.tar.gz"
done
tar xf benchmarks-scripts.tar.gz
export PATH="$PWD/programs-$target/usr/bin:$PATH"
python3 -I "programs-$target/check.py"
"./programs-$target/benchmarks/lmbench/run.sh"
./benchmarks-scripts/run.sh octane node
```

脚本与原生测试用法见 [BENCHMARKS.md](crossbuild/BENCHMARKS.md)。运行 `python3 -m venv .venv` 可离线创建带 pip 的虚拟环境。

- `7zip`（`7zz`）和 `lzbench` 随独立测试合集发布。
- `bzip2`、`strace`、`stress-ng`、`memtester` 和 `iperf3` 仅支持 `--static`。`strace` 只解码目标原生 ABI。
- `iperf3` 关闭 OpenSSL 和 SCTP 支持。为避免 QEMU User 下的拥塞算法字段损坏 JSON 输出，
  当前版本使用系统默认拥塞算法，不提供 `-C` 和 `--snd-timeout`。
- 静态 SQLite CLI 关闭了 readline 和动态扩展加载。
- `zlib-ng` 使用独立的 `libz-ng.a`，可与 `zlib` 同时安装和链接。两者有同名类型定义，
  请在不同的源文件中分别包含 `zlib-ng.h` 和 `zlib.h`。
- `mbw` 使用上游 `v2.0` 发布归档，其内置帮助仍显示 `v1.5`。

#### Linux 内核发布包

内核发布覆盖 riscv64、aarch64、i686、x86_64 和 loongarch64。`latest-images` 的标准内核分为三个包，可按需解压到同一目录。`latest-mini-kernels` 的最小内核关闭模块支持，只发布启动包。

| 文件 | 解压位置 | 内容 |
|---|---|---|
| `linux-<arch>-image.tar.gz` | `linux-<arch>/` | 顶层 `boot.sh`、`boot/` 下的标准内核和 initramfs、`bin/` 下的目标架构程序 |
| `linux-<arch>-headers.tar.gz` | `linux-<arch>/build/` | Kbuild、内核头文件、生成文件、`.config`、`Module.symvers` 和宿主机工具 |
| `linux-<arch>-modules.tar.gz` | `linux-<arch>/lib/modules/<kernel.release>/` | 内核配置中选为 `=m` 的模块和依赖索引 |
| `linux-<arch>-image-min.tar.gz` | `linux-min-<arch>/` | 最小内核及与标准版相同的启动脚本和用户空间 |

- 每个包只写自己的清单。组合使用时，核对 `manifests/image.txt`、`manifests/headers.txt` 和 `manifests/modules.txt` 的构建标识、内核发行版本和配置 SHA256。最小版只有 `manifests/image.txt`。
- CI 通过 `INSTALL_MOD_STRIP=1` 执行 `--strip-debug`，保留加载所需的符号和重定位信息。本地可在构建命令前加同一环境变量。
- 两种镜像的 `boot/` 都包含 `vmlinux`、`config`、`System.map` 和 `initrd.cpio`。i686 和 x86_64 另带 `bzImage`，aarch64 和 riscv64 另带 `Image`，loongarch64 直接启动 `vmlinux`。
- `bin/busybox` 和 `bin/coremark` 供目标架构使用，客户机中的 CoreMark 仍位于 `/root/coremark`。
- 可从 `/proc/config.gz` 查看配置。最小内核通过 `/dev/loop-control` 按需创建 loop 设备。

| 类别 | 两种内核均内建 | 标准内核额外内建 |
|---|---|---|
| VirtIO | PCI、MMIO、块设备、SCSI、网卡、串口、9P、RNG、Balloon、VirtioFS、vsock、GPU，源码支持时还包括 RTC 及其 RTC class 和 PTP 接口 | — |
| 存储 | NVMe、loop | USB 大容量存储、UAS、光驱、设备映射器（多路径、加密、快照、精简配置、校验、缓存、RAID） |
| 文件系统 | ext4（含 POSIX ACL）、VFAT、UTF-8 文件名（NLS）、OverlayFS、SquashFS（ZLIB、XZ、Zstd） | exFAT、ISO9660（Joliet、zisofs）、Btrfs、XFS、F2FS、磁盘和 tmpfs 配额、NFSv3/v4 和 CIFS 客户端 |
| 网络 | packet socket、TUN/TAP | E1000/E1000E、veth、网桥、802.1Q VLAN、VXLAN、TCP/UDP 套接字诊断、策略路由、网桥 VLAN 过滤、FQ-CoDel、网桥过滤、连接跟踪、NAT、nftables 和部分 Xtables 扩展 |
| 系统 | Zstd 压缩的 initramfs、System V IPC、POSIX 消息队列、`binfmt_misc` | PCIe 热插拔、PCI pvpanic、configfs、securityfs、用户命名空间、内存 cgroup、CFS 带宽控制、PSI、BPF JIT、cgroup BPF、fanotify、进程 I/O 统计、块设备限速 |

标准内核额外内建 KVM、vhost-net、vhost-vsock、MACVLAN 和 MACVTAP。i686 和 x86_64 同时内建 Intel 和 AMD 的 KVM 驱动。作为宿主机创建虚拟机需要平台提供硬件虚拟化能力。标准内核关闭 Xen，保留 x86 的 PVH 引导支持。

标准内核内建 VFIO PCI、IOMMUFD、SR-IOV、PCIe AER 和 VFIO 设备字符接口。i686、x86_64 和 aarch64 同时保留传统的 VFIO 组及 Type1 接口，并支持 VirtIO IOMMU。两个 x86 目标内建 Intel IOMMU，检测到 Intel DMAR 单元时默认启用 DMA 重映射。x86_64 另启用 AMD IOMMU 和中断重映射。aarch64 内建 Arm SMMU 和 SMMUv3 驱动，riscv64 内建 RISC-V IOMMU 驱动。

PCI 直通需要平台、IOMMU 驱动及中断隔离支持。riscv64 和 loongarch64 只配置现代 VFIO 接口，不能据此确认具体平台可用。标准内核关闭 VFIO 的无 IOMMU 模式。

标准内核启用 KSM，匿名内存透明大页的默认策略为 `madvise`。64 位标准内核另启用 NUMA 和自动 NUMA 平衡。标准包不生成 DWARF 调试信息。自定义配置和最小内核不应用这些标准包设置。

#### 启动和模块开发

将 `qemu-system-<arch>` 放入 `PATH`。运行 `boot.sh` 可进入交互 shell，传入命令则执行后关机。
i686 使用 `qemu-system-i386` 和 `qemu32`。x86_64 的 `boot.sh` 默认使用 `Haswell`，`test-qemu-run.sh` 使用 `qemu64`。

```bash
tar -xzf linux-riscv64-image.tar.gz
./linux-riscv64/boot.sh 'uname -a'

tar -xzf linux-riscv64-image-min.tar.gz
./linux-min-riscv64/boot.sh
./linux-min-riscv64/boot.sh /root/coremark
```

编译外部模块只需 headers 包和交叉工具链，`my-module/` 中应有 `Kbuild` 或 `Makefile`。
开发包中的 `modpost`、`fixdep` 等工具面向 Linux x86_64 宿主机，需要兼容的 glibc，部分还需要 libelf。

```bash
tar -xzf linux-riscv64-headers.tar.gz
tar -xJf cross-riscv64-linux-gnu.tar.xz
make -C "$PWD/linux-riscv64/build" ARCH=riscv \
    CROSS_COMPILE="$PWD/cross-riscv64-linux-gnu/bin/riscv64-linux-gnu-" \
    M="$PWD/my-module" modules
```

`ARCH` 使用内核架构名。riscv64、aarch64、loongarch64 分别对应 `riscv`、`arm64`、`loongarch`，i686 和 x86_64 均对应 `x86`。

要在客户机使用内核自带模块，可将 modules 包中的 `lib/modules/` 加入 initramfs，启动后运行 `depmod -a` 再用 `modprobe` 加载。

```bash
(
    set -e
    test_dir=$(mktemp -d)
    tar -xzf linux-riscv64-image.tar.gz -C "$test_dir"
    tar -xzf linux-riscv64-modules.tar.gz -C "$test_dir"
    cd "$test_dir/linux-riscv64"
    find lib | cpio -o -H newc >> boot/initrd.cpio
    ./boot.sh
)
```
