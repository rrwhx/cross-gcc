# coremark

仓库根目录一键构建

```bash
./crossbuild/build.py coremark --toolchain riscv64-gcc16 --profile rv64gc -j 16
```

## 手动交叉编译

在空目录启动 Bash，按实际安装位置修改工具链路径。QEMU 用于功能检查。

```bash
set -e
target=riscv64-linux-gnu
export PATH="$HOME/cross-gcc/cross-$target/bin:$PATH"
export CC="$target-gcc" CXX="$target-g++" AR="$target-ar" RANLIB="$target-ranlib"
export CFLAGS="-march=rv64gc -mabi=lp64d -O3 -g" CXXFLAGS="-march=rv64gc -mabi=lp64d -O3 -g"
git init coremark
cd coremark
git remote add origin https://github.com/eembc/coremark.git
git fetch --depth=1 origin 96a71e474305e2ba177bcc5427a46f5429582bc8
git checkout --detach FETCH_HEAD
make -j 16 PORT_DIR=posix OPATH=out/ compile \
  PORT_CFLAGS="-O3 -g -march=rv64gc -mabi=lp64d" \
  XCFLAGS="-static -DPERFORMANCE_RUN=1" LDFLAGS=-static CC="$CC"
install -Dm755 out/coremark.exe stage/usr/bin/coremark
file stage/usr/bin/coremark
"$target-readelf" -h -A -d stage/usr/bin/coremark
qemu-riscv64 stage/usr/bin/coremark
```
