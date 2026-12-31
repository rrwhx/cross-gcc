# Linux 静态测试程序

从 [latest-programs](https://github.com/rrwhx/cross-gcc/releases/tag/latest-programs) 下载对应架构的 `benchmarks-<target>.tar`。外层只打包，内层保留每个项目的 .tar.gz。以 RISC-V 为例：

```sh
tar xf benchmarks-riscv64-linux-gnu.tar
cd benchmarks-riscv64-linux-gnu
sha256sum -c SHA256SUMS.txt
tar xzf multiload-riscv64-linux-gnu.tar.gz
./multiload-riscv64-linux-gnu/run.sh
```

单包解压后可直接使用 `usr/bin/`。自定义参数替换默认示例。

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
| tree-sitter | C 静态库和头文件，位于 `usr/lib` 和 `usr/include`，无 CLI |

自行编译示例：`./crossbuild/build.py --only multichase --target riscv64-linux-gnu --static --strip`。在宿主上用 QEMU 时直接运行目标二进制，例如 `qemu-riscv64 usr/bin/multichase -m 4m -n 2`。
