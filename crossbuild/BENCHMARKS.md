# Linux 原生和脚本测试

## 原生测试

从 [latest-programs](https://github.com/rrwhx/cross-gcc/releases/tag/latest-programs) 下载 `benchmarks-<target>.tar.gz`，解压一次即可运行。以 RISC-V 为例：

```sh
tar xf benchmarks-riscv64-linux-gnu.tar.gz
cd programs-riscv64-linux-gnu/benchmarks/multiload
sha256sum -c SHA256SUMS.txt
./run.sh
```

只需某个项目时，`./download-releases.py -p multiload -a rv64` 会缓存并校验整个合集，再生成 `multiload-riscv64-linux-gnu.tar.gz`。解压单项得到同样的 `programs-riscv64-linux-gnu/benchmarks/multiload/`。每个项目保留自己的 `usr/bin/`、`run.sh`、`VERSIONS.txt` 和文件校验清单。自定义参数替换默认示例。

| 包 | 示例或说明 |
|---|---|
| multichase | `./run.sh -m 4m -s 64 -n 2` 指针追踪 |
| multiload | `./run.sh -t 2 -m 32m -n 2 -l memcpy-libc` 内存带宽 |
| lmbench | `./run.sh lat_mem_rd 64 64 4096`，仅收录本地测试，去掉 RPC 声明 |
| sysbench | 经典 0.4.12，默认 memory。线程测试用 `./run.sh --test=threads --num-threads=2 --max-requests=100 run` |
| circustent | pthread 原子操作，`./run.sh -l` 查看测试 |
| spinlock、core-to-core | 自旋锁和核间延迟，遍历 CPU，可能很慢。建议在真机运行 |
| coremark、coremark-pro | 后者默认运行 core.exe 自检，可换 `./run.sh sha-test.exe -v1 -i1 -c1`。示例不代表认证分数 |
| dhrystone、whetstone、linpack | UnixBench 整数、双精度浮点、经典 C 版 LINPACK |
| npb | NPB-CPP 串行 Class S，例如 `./run.sh npb-cg-S` |
| simdjson、sonic-cpp | `./run.sh input.json 100`，内附小样本。x86-64 Sonic 需要 SSE4.2 和 PCLMUL |
| git、lzbench | 精简 Git 仅提供本地内建命令；压缩测试用 `./run.sh -elz4 FILE` |
| 7zip | `./run.sh` 调用上游 `7zz b 1 -mmt1 -md18`，不需要压缩样本 |
| fftw-bench | `./run.sh -s icf1024`，上游 FFTW tests/bench 自行准备数组，区分规划和执行时间 |
| openblas-bench | `./run.sh openblas-bench-dgemm 64 256 64`，也提供 `openblas-bench-sgemm` 和 `openblas-bench-daxpy` |
| openssl-speed | `./run.sh -seconds 1 -bytes 1024 -evp sha256`，参数传给 `openssl speed` |
| isa-l-bench | `./run.sh erasure_code_perf -k 4 -p 2 -e 1 -s 64K`，也可执行 `./run.sh crc32_ieee_perf` |
| glibc-bench | 默认 `bench-strlen`，可用 `./run.sh bench-memcpy > memcpy.json` 记录上游输出 |

[glibc benchtests](https://github.com/bminor/glibc/tree/master/benchtests) 包含 `bench-memcpy`、`bench-memcpy-random`、`bench-memmove`、`bench-memset`、`bench-memcmp`、`bench-strlen`、`bench-strcmp` 和 `bench-strchr`。数据、长度和对齐由上游定义。测量对象为打包时静态链接的 glibc。比较时保留 `timing_type`、实现名和输入参数，按同一单位比较，避免混用周期与纳秒。

OpenBLAS 基准使用单线程和明确指定的基础 CPU 内核。ISA-L 的向量路径取决于工具链和硬件。QEMU 仅用于功能检查，性能数据请在目标真机采集。tree-sitter 的头文件和静态库已移至 `libs-<target>.tar.gz`。

自行编译示例：`./crossbuild/build.py multichase --target riscv64-linux-gnu --static --strip`。在宿主上用 QEMU 时直接运行目标二进制，例如 `qemu-riscv64 usr/bin/multichase -m 4m -n 2`。

## 脚本测试

所有架构共用 `benchmarks-scripts.tar.gz`。在目标机上解压脚本包与所需的运行时，把 `programs-<target>/usr/bin` 加入 PATH。可以单独使用 Python 或 JS。无需联网安装 npm 或 pip 依赖。

```sh
target=x86_64-linux-gnu
tar -xf benchmarks-scripts.tar.gz
tar -xf "js-$target.tar.gz"
tar -xf "python-$target.tar.gz"
export PATH="$PWD/programs-$target/usr/bin:$PATH"
cd benchmarks-scripts
./run.sh --help
./run.sh octane node
./run.sh octane jsc
./run.sh octane d8
./run.sh node buffers bytes=1024
./run.sh jetstream3 d8 hash-map
./run.sh pybench --list
./run.sh pybench -b '^CompareIntegers$' --fast
./run.sh pyperformance nbody --fast
```

- [benchmark-octane](https://github.com/dai-shi/benchmark-octane) 只打包一份 Octane 2.0。Node 执行顶层 `run.js`，JSC 和 d8 使用同一份 `lib/octane/` 测试。输出中 `Score (version 9)` 为该套件的计分版本，缺少总分时入口返回失败。
- [Node.js Benchmark](https://github.com/nodejs/node/tree/v26.15.1/benchmark) 提供 `buffers`、`events`、`path`、`url`（WHATWG）、`es`、`zlib` 各一个用例。可用 `--test` 快速自检。Node 和 pyperf 会创建子进程，建议直接在目标系统内执行。
- [JetStream 3](https://github.com/WebKit/JetStream) 仅收录 `hash-map`、`cdjs`、`gaussian-blur` 三个纯 JS 单项，支持 d8 和 JSC。其输出只代表选定项目。当前 RISC-V 和 LoongArch 的 JSC 关闭了 JIT，LoongArch 的 Node 默认关闭 JIT，比较时应标明引擎配置。
- [pybench](https://github.com/vstinner/pymicrobench) 与 [PyPerformance](https://github.com/python/pyperformance) 共用随包的 pyperf 和 six。后者仅运行 `nbody`、`richards`、`fannkuch`、`nqueens` 和 `spectral_norm` 的上游脚本。默认计时不要求 psutil，需要 psutil 的内存跟踪等功能未包含在内。

构建主机可用 `./crossbuild/build-benchmark-scripts.sh` 重新生成脚本包。每份源码和 wheel 的地址、版本或提交以及摘要均列于包内 `VERSIONS.txt`。
