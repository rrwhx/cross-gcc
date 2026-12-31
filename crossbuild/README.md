# Linux 交叉编译与静态链接

独立测试包见 [程序和运行示例](BENCHMARKS.md)，按项目和架构分别发布。
在仓库根目录执行。需要 Python 3.9+、Bash 4.4+、Git、目标工具链和各包所用的 Make 或 CMake 等工具。下载依赖前按本机网络设置代理。框架使用仓库公共下载和 Git 缓存逻辑。

## 常用命令

```bash
./crossbuild/build.py --list
./crossbuild/build.py --only coremark --dry-run
./crossbuild/build.py --only coremark,x264,x265 --profile rv64gc -j 32
./crossbuild/build.py --only coremark --toolchain riscv64-clang22 --profile rv64gc
./crossbuild/build.py --only coremark --toolchain riscv64-clang23 --profile rv64gc
./crossbuild/build.py --only coremark --toolchain riscv64-gcc16-musl --profile rv64gc
./crossbuild/build.py --only coremark --toolchain aarch64-gcc15
./crossbuild/build.py --only coremark --toolchain riscv64-gcc16 --profile rv64gcv
./crossbuild/build.py --only coremark --toolchain riscv64-gcc16 --profile rva23u64
./crossbuild/build.py --only x264,x265 --static-libs
./crossbuild/build.py --only x264 --shared
./crossbuild/build.py --only v8 --strip -j 32
```

普通包默认使用 riscv64-gcc15，目标为 RISC-V 64 Linux。省略 profile 时沿用工具链和上游包的 ISA 选择。需要限定 RV64GC 时显式指定 `--profile rv64gc`。并发优先级为 `-j`、`JOBS`、CPU 数。大项目建议根据内存显式指定。

用 `--list` 查看每个包支持的链接方式和默认值。命令行和 profile 都未指定链接方式时，支持静态链接的包默认使用 `static`，其余包使用 `shared`。例如 `./crossbuild/build.py --only coremark,champsim --native` 会静态构建 CoreMark，并允许 ChampSim 使用动态依赖。静态构建失败时不会自动切换链接方式。

已有 V8 工作树可用 `--v8-root /path/to/v8`。V8 单独构建，支持 Linux x86_64、aarch64 和 riscv64。用 `--target` 选择目标，或用 `--native` 构建本机版本。V8 使用内置 Clang，GCC 工具链只提供静态运行库，使用目标默认 ISA。首次下载会同步 Chromium 依赖，需较大磁盘空间。见 [V8 独立复现](packages/v8/README.md)。

## 选择工具链和 ISA

使用系统工具链时，本机编译用 `--native`，交叉编译只传 `--target`，从 `PATH` 查找对应前缀的工具。

```bash
./crossbuild/build.py --only coremark --native
./crossbuild/build.py --only coremark --target riscv64-linux-gnu
```

工具链命名采用 `<架构>-<编译器><主版本>[-<libc>]`，默认省略 glibc。小版本升级时只更新 JSON 中的安装路径。
[toolchains](configs/toolchains) 中的 JSON 指定目标三元组、GCC 工具链根目录和可选的 LLVM 路径。相对路径从仓库根解析，默认与 [构建预设](../run-build-presets.sh) 对齐。LLVM 使用所选 GCC 的头文件、sysroot 和运行库。

命名配置引用已安装的工具链。仅当主目录缺失时，才会采用配置中的 `fallback_root` 或 `fallback_llvm`，并在构建前提示实际路径。也可以直接指定 GCC 工具链目录。

```bash
./crossbuild/build.py --only coremark --target riscv64-linux-gnu \
    --toolchain-dir ./cross-riscv64-linux-gnu \
    --march rv64gc --mabi lp64d --static
```

默认不选 profile，目录名中的 `default` 只是标签。内置的 `rv64gc`、`rv64gcv` 和 `rva23u64` 只设置 `-march`。ABI 沿用工具链默认值，可用 `--mabi` 覆盖。优化等级和调试信息由项目决定。RVA23U64 包含 RVV，默认 riscv64-gcc15 不识别该名称，请显式选择 riscv64-gcc16。

[profiles](configs/profiles) 的字段均可选。命令行覆盖 profile 中的 ISA、ABI 和链接模式。目标编译器包装脚本将参数传给编译器，避免修改系统全局环境。配置的优化和调试参数优先于包内默认值。不要将目标编译器用于宿主工具。

| 选项 | 行为 |
| --- | --- |
| `--static` | 所选包都必须支持静态链接，可执行文件不得有 PT_INTERP 或 DT_NEEDED，允许静态 PIE |
| `--static-libs` | x264、x265 静态链接编解码库，允许动态系统库 |
| `--shared` | 所选包都必须支持动态构建方式 |
| `--strip` | 仅精简安装到 bin、sbin 的 ELF 文件 |
| `--native` | 使用宿主编译器 |
| `--dry-run` | 预览包、配置和路径，跳过下载、工具链检查和编译 |

## 指定包版本

用 `--version 包名=版本` 覆盖单个包的默认版本。每个包可指定一次，适用于选中的包及其依赖，也可用于 `--fetch` 和 `--release`。

```bash
./crossbuild/build.py --only zlib,zstd --version zlib=1.3.1 --version zstd=1.5.6
./crossbuild/build.py --only fio --version fio=git:fio-3.40
./crossbuild/build.py --only coremark --version coremark=git
```

归档包沿用配方的压缩格式和镜像，SQLite 使用普通版本号，配方会换算归档编号。Git 包用 `git` 跟随远端默认分支，或用 `git:REF` 指定分支、标签或完整提交。清单记录请求的版本和实际 Git 提交。使用 `--src-dir` 或 `--v8-root` 时由本地源码决定版本。V8 的提交和补丁固定，不支持版本覆盖。

## Python 运行时

五个 Linux 目标都提供两种独立的运行包。构建时用 `--only` 选择配方，两个版本分别安装到不同目录。

| 配方 | 发布包 | 适用场景 |
|---|---|---|
| `python` | `python-<target>.tar.gz` | 完全静态链接，适合标准库和纯 Python 包 |
| `python-dynamic` | `python-dynamic-<target>.tar.gz` | 动态导出 Python C API，支持兼容的第三方原生扩展 |

[CPython 配方](packages/python/package.py) 选用 [python.org 的稳定源码包](https://www.python.org/downloads/source/)。需要 Linux、C/C++ 工具链、Make、CMake、Perl 和带 zlib 的宿主 Python。配方会从同一份源码先构建宿主解释器，再生成目标解释器所需的冻结模块。用 `CC_host` 指定宿主 C 编译器。

```bash
./crossbuild/build.py --only python --target riscv64-linux-gnu \
    --toolchain-dir ./cross-riscv64-linux-gnu --install-dir ./python-rv --strip -j 4
qemu-riscv64 ./python-rv/usr/bin/python3 -I crossbuild/packages/python/check.py

./crossbuild/build.py --only python-dynamic --target riscv64-linux-gnu \
    --toolchain-dir ./cross-riscv64-linux-gnu --install-dir ./python-dynamic-rv --strip -j 4
```

两个配方都会静态链接 zlib、bzip2、XZ、Zstd、SQLite、[libffi](https://github.com/libffi/libffi/releases/latest) 和 [OpenSSL LTS](https://openssl-library.org/source/)，将可用的标准库 C 扩展内建到解释器。请保留各配方的默认链接方式，解压到新目录并保留整个 `usr/` 布局。

动态版使用目标工具链的 glibc 2.33 或更高版本。静态入口 `usr/bin/python3` 通过 `/proc/self/exe` 定位 `usr/lib/python-runtime/` 中的加载器、解释器和共享库。目标机需挂载 `/proc`，无需安装 glibc。启动后 `/proc/self/exe` 指向加载器，Python 子进程应使用 `sys.executable`。原生 wheel 须匹配目标架构和 Python ABI，额外依赖的共享库需另行提供。

运行包保留 CPython 随附的 pip wheel，默认不安装 pip。在目标机上将运行包放到最终位置后，可在包目录中离线创建自带 pip 的虚拟环境。

```bash
usr/bin/python3 -I check.py
usr/bin/python3 -m venv .venv
.venv/bin/python -m pip --version
source .venv/bin/activate
```

Fish 用户用 `source .venv/bin/activate.fish` 激活环境。如需给基础解释器安装 pip，在可写的包目录运行 `usr/bin/python3 -m ensurepip --default-pip` 即可。创建虚拟环境前无需执行这一步。移动运行包后请重新创建虚拟环境。

基础解释器和虚拟环境共用随包的 CA 证书和时区数据，无需先安装 pip。

- 构建时从随附的 pip wheel 提取 certifi 根证书。启动时 `sitecustomize.py` 将 `SSL_CERT_FILE` 默认设为包内的 `usr/share/ca-certificates/cacert.pem`，保留用户指定的值。使用 `python3 -S` 会跳过此设置。
- `--fetch` 一并缓存 [tzdata 通用 wheel](https://pypi.org/project/tzdata/#files)。构建时将其解包到标准库目录，`zoneinfo` 优先查找系统时区，缺失时使用随包数据。可设 `PYTHONTZPATH=""` 仅使用包内数据。

两版均通过 CPython 的 `make install` 安装目标架构的开发头文件（含 `Python.h`、`pyconfig.h`）、配置 Makefile 和 `usr/bin/python3-config`。可用 `usr/bin/python3-config --includes` 查看当前包的头文件路径。运行包不含 Tk、测试套件、嵌入 Python 所用的 `libpython*.a` 或编译器。

需要从源码安装 `psutil` 等原生扩展时，请使用动态版。目标环境还需提供匹配的编译器、系统开发文件和扩展自身的依赖。静态版即使有头文件也无法常规加载第三方 `.so` 扩展。

## JavaScript 运行时

`node`、`jsc` 和 `v8` 只接受静态构建。它们与普通 Programs 分开构建，按架构合并到同一 Release 的 `js-<target>.tar.gz`。CI 逐项校验架构、静态链接和产物摘要，并在本机或 QEMU 下运行 JavaScript 和 Intl 测试。安装树按运行时、目标和配方缓存，复用时仍需通过校验。

```bash
target=riscv64-linux-gnu
./crossbuild/build.py --only node,jsc --target "$target" --toolchain-dir "./cross-$target" \
    --install-dir "./js-$target" --strip -j 4
./crossbuild/build.py --only v8 --target "$target" --install-dir "./js-$target" --strip -j 4
qemu-riscv64 "./js-$target/usr/bin/node" -p 'process.version'
qemu-riscv64 "./js-$target/usr/bin/jsc" -e 'print(6*7)'
qemu-riscv64 "./js-$target/usr/bin/d8" -e 'print(version())'
```

- [Node.js](packages/node/package.py) 使用 [LTS 源码归档](https://nodejs.org/dist/)，构建 `node` 可执行文件，保留内置 ICU 和 OpenSSL，不打包 npm，关闭需要 Rust 的 Temporal。LoongArch64 默认启用 `--jitless`，避免 QEMU User 下的 JIT 崩溃。安装 Ninja 和支持 C++20 的新版本宿主编译器，可通过 `CC_host`、`CXX_host`、`AR_host` 指定。交叉编译时使用本机工具生成快照。
- [JavaScriptCore](packages/jsc/package.py) 使用 [WebKitGTK 稳定版](https://webkitgtk.org/releases/) 的 JSCOnly 端口，需要 CMake、Ninja、Ruby、Perl、gperf、Bison、Flex 和支持 C++23 的编译器。脚本校验 Debian 目标 ICU 开发包后用 `dpkg-deb` 解包到工作目录。也可指定 `JSC_ICU_ROOT`，其中须有 `include/unicode` 和 `lib` 或 `lib/<target>` 下的 `libicui18n.a`、`libicuuc.a`、`libicudata.a`。x86_64、AArch64 保留 JIT，RISC-V 和 LoongArch 采用 C++ 解释器，关闭 JIT 和 WebAssembly。
- [V8](packages/v8/README.md) 单独构建 `d8`，支持 x86_64、aarch64、riscv64。当前固定版本的 Chromium 未提供 LoongArch sysroot。`d8`、`snapshot_blob.bin` 和 `icudtl.dat` 需放在同一目录。

## 压缩工具及源码来源

前六个包随 `--release` 构建。7-Zip 和 lzbench 可按需选用。

| 配方 | 主要产物 | 上游稳定版查询 | 源码归档或 Git 标签格式 |
| --- | --- | --- | --- |
| [gzip](packages/gzip/package.py) | `gzip` | [GNU 发布目录](https://ftp.gnu.org/gnu/gzip/) | `gzip-{ver}.tar.xz` |
| [bzip2](packages/bzip2/package.py) | `bzip2`、`bzip2recover`、`libbz2.a` | [Sourceware](https://sourceware.org/bzip2/downloads.html) | `bzip2-{ver}.tar.gz` |
| [xz](packages/xz/package.py) | `xz`、`liblzma.a` | [XZ Utils 发布页](https://github.com/tukaani-project/xz/releases/latest) | `v{ver}` 发布附件 `xz-{ver}.tar.xz` |
| [libdeflate](packages/libdeflate/package.py) | `libdeflate-gzip`、`libdeflate-gunzip`、`libdeflate.a` | [ebiggers/libdeflate](https://github.com/ebiggers/libdeflate/releases/latest) | `v{ver}` |
| [brotli](packages/brotli/package.py) | `brotli`、编码、解码及公共库 | [google/brotli](https://github.com/google/brotli/releases/latest) | `v{ver}` |
| [pigz](packages/pigz/package.py) | `pigz`、`unpigz` | [pigz 官方下载页](https://zlib.net/pigz/) | `pigz-{ver}.tar.gz` |
| [7zip](packages/7zip/package.py) | `7zz` | [ip7z/7zip](https://github.com/ip7z/7zip/releases/latest) | `{ver}`（保留小版本前导零） |
| [lzbench](packages/lzbench/package.py) | `lzbench` | [inikep/lzbench](https://github.com/inikep/lzbench/releases/latest) | `v{ver}` |

升级时核对上游稳定版，修改配方里的 `version`。下载地址由 [mirrors.sh](../mirrors.sh) 拼接。可以先用 `--version` 和 `--fetch` 验证新版归档。

```bash
./crossbuild/build.py --only gzip,bzip2,xz,libdeflate,brotli,pigz --strip
./crossbuild/build.py --native --only 7zip,lzbench --install-dir ./bench
./bench/usr/bin/7zz b -mmt1
./bench/usr/bin/lzbench -t0,0 -i1,1 -elz4/zstd,1 README.md
```

pigz 自动构建并链接同一目标的 zlib，可用 `--version zlib=版本号` 覆盖。官方 7-Zip 的独立命令为 `7zz`，部分发行版的 `7z` 来自 p7zip。lzbench 使用上游随附的 C/C++ 编解码器，关闭对宿主 Cargo 和 Zig 的自动探测。

## 下载一次，多次编译

以下命令可以按顺序运行。先准备源码，再切换工具链。预取阶段无需安装目标编译器，仍需网络和软件包自身的下载工具。

```bash
./crossbuild/build.py --only coremark,x265 --fetch
./crossbuild/build.py --only coremark --toolchain aarch64-gcc15
./crossbuild/build.py --only coremark --toolchain riscv64-clang22 --profile rv64gc
./crossbuild/build.py --only x265 --profile rv64gc --rebuild
./crossbuild/build.py --only x265 --profile rv64gc
```

- 默认归档缓存为 `crossbuild/out/cache/downloads`。用 `--download-dir` 复用已有压缩包目录。解压结果和 Git 工作树放在 `crossbuild/out/cache/sources/<包>/<源码标识>/`。工具链、ISA 和链接模式不影响源码标识。
- 固定提交在首次获取后可离线复用。使用 HEAD、分支或标签的配方仍会检查远端。请把实验改动放在独立工作树，公共 Git 缓存检测到修改会停止。相同源码的任务会等待前一个任务释放锁。
- CMake 和 V8 的 Ninja 可增量构建。修改 `CMAKE_PREFIX_PATH`、`CMAKE_TOOLCHAIN_FILE` 或 `CMAKE_GENERATOR` 的值会选择新的 CMake 构建目录。原路径下的工具链文件内容变更时请用 `--rebuild`。`--rebuild` 选择新构建目录，旧目录保留，后续任务使用新目录。Make、configure 和就地构建脚本每次在独立副本中构建。旧的按工具链保存的源码不会自动搬迁。
- 复用本地修改时提供单个包的源码根目录。普通包不执行 Git 更新，非 Git 目录也可使用。CMake 直接读取外部源码，输出目录应位于源码树之外。V8 要求已同步依赖并匹配配方提交和补丁，仍在源码的 out 下写入 GN 和 Ninja 产物。

```bash
./crossbuild/build.py --only x264 --src-dir ~/projects/x264 --profile rv64gc
./crossbuild/build.py --only v8 --src-dir ~/test_copilot/javascript/v8 --strip -j 32
```

构建前会检查外部源码与工作、构建、日志、安装、下载和清单路径是否冲突。V8 仍在源码自己的 out 目录内生成 GN 产物。公共缓存和通过 `--src-dir` 指向该缓存的任务使用同一把源码锁。不同任务若共享工作目录或构建目录，后启动的任务直接报错。要并行构建，请分别指定不同的目录。

## 产物和验证

默认目录为 `crossbuild/out/<工具链>-<配置>-<链接方式>-<摘要>/`。其中 `install/usr/bin` 存放可执行程序，`logs-*/build-manifest.json` 记录本次构建的命令、输入版本、ELF 信息和 SHA256。默认目录不会写入目标 sysroot。显式指定工作目录时请自行隔离不同配置。

```bash
./crossbuild/build.py --only coremark --profile rv64gc \
    --install-dir "$PWD/crossbuild/out/demo" \
    --manifest "$PWD/crossbuild/out/demo/manifests/rv64gc.json"
qemu-riscv64 crossbuild/out/demo/usr/bin/coremark
```

未安装时优先收集 `install_files` 中的路径，其次按 `program` 查找，未声明时自动发现。安装时保留安装清单，显式声明程序时仅对这些程序执行目标 ELF 校验。

普通 RISC-V 工具链通过目标编译器的 `__riscv_xlen` 和 `__riscv_vector` 判断位宽和向量支持。程序 ELF 只接受 EXEC 和 DYN。普通 Linux 工具链先试链接 C 程序，随后按探测结果核对 ELF 的 Machine、Class 和字节序。V8 使用专用 Clang 和 Chromium sysroot 试链接并检查目标架构。构建后检查目标可执行 ELF 的架构、位宽、动态依赖和显式指定的 RISC-V 浮点 ABI。显式指定无 V 的 RISC-V ISA 时检查 ELF 属性是否混入 V。ELF 属性无法证明每条指令都被目标硬件支持。静态 glibc 程序如果运行时调用 dlopen，插件仍可能要求特定共享库。跨平台部署前需要验证实际工作负载。

使用 `--no-install` 时仍校验配方声明的程序，包括嵌套路径。V8 的清单包含 `d8`、`snapshot_blob.bin` 和 `icudtl.dat`，只对 `d8` 校验 ELF。ChampSim 默认将 `bin/champsim` 安装为 `/usr/bin/champsim`，实际链接方式由上游决定。

## 查看命令和独立复现

默认终端打印关键命令、工作目录、编译参数、安装及 ELF 检查步骤。加 `--verbose` 可实时查看阶段输出，同时保留日志。首次调试可指定日志目录，避免查找配置摘要。

```bash
./crossbuild/build.py --only coremark --profile rv64gc --strip -j 8 \
    --log-dir "$PWD/crossbuild/out/demo-logs" --verbose
logs="$PWD/crossbuild/out/demo-logs/coremark"
cat "$logs/commands.log"
bash -x "$logs/reproduce.sh"
```

不指定 `--log-dir` 时，在对应配置的 `logs-<target>/<包名>/` 下查看。终端末尾和清单的 `inputs.reproduce` 会给出脚本路径。

- `commands.log` 记录本次实际执行的构建命令，`configure.log`、`build.log`、`install.log` 等按实际阶段生成。相同日志目录下的同名文件会被下次构建覆盖。
- `reproduce.sh` 从已准备好的本地源码开始，要求原工具链、构建工具及依赖仍可用。它内联目标编译器包装脚本、Meson 交叉文件或 GN 参数，补齐增量 CMake 本次跳过的配置步骤。无需调用 Python 构建框架。脚本检查 Git HEAD，未提交修改和外部依赖不会被打包。
- 执行脚本前，请加载运行 `build.py` 时的基础环境，包括自定义编译参数、依赖搜索路径及代理等。脚本仅记录各命令相对基础环境的新增、修改和删除操作。工具链目录追加到当前 PATH 前端。每组变更在子 shell 中生效，命令结束后自动恢复。显式修改的变量值可能包含敏感信息，分享前请检查。
- 每次执行脚本都会在 `TMPDIR`（默认 /tmp）创建独立目录，程序安装在该目录的 `install/` 下。V8 额外在源码的 `out/replay.*` 中全量编译。脚本打印 readelf 信息，完全静态模式还检查 INTERP 和 NEEDED。完整架构和 ABI 校验由构建框架执行。
- 进入包构建后，即使某一步失败也会保留已记录步骤，便于重现错误。下载、工具链预检和 Git 同步不在脚本中。日志和脚本包含本机路径、构建参数及选取的构建环境变量，分享前请检查内容。

## 增加软件包

所有内置配方均位于 [`packages/`](packages/)。新增包时创建 `packages/<名称>/package.py`，用 `recipe(PackageDef)` 返回与目录同名的包定义。可选的 `configure(pkg, args)` 调整特定包参数。复杂包可额外实现 `source(engine, pkg)` 和 `build(engine, pkg, src, work, dest, result)`。这些 Python 文件在启动时加载，只使用可信代码。选用原有后端时可参考以下配方和手动命令。

- [CoreMark](packages/coremark/README.md) 使用 Make。
- [x264](packages/x264/README.md) 使用手写 configure。
- [x265](packages/x265/README.md) 使用 CMake。
- [V8](packages/v8/README.md) 使用 gclient、GN 和 Ninja。

标记 `release_default=True` 的包加入发布集。CI 使用 `--release --static --strip`，显式指定安装树和清单。离线回归测试执行 `python3 -B crossbuild/test_build.py`。
