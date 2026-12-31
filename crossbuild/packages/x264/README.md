# x264

仓库根目录一键构建

```bash
./crossbuild/build.py x264 --toolchain riscv64-gcc16 --profile rv64gc -j 16
```

## 手动交叉编译

在空目录启动 Bash，按实际安装位置修改工具链路径。QEMU 用于功能检查。

```bash
set -e
target=riscv64-linux-gnu
export PATH="$HOME/cross-gcc/cross-$target/bin:$PATH"
export CC="$target-gcc" CXX="$target-g++" AR="$target-ar" RANLIB="$target-ranlib"
export CFLAGS="-march=rv64gc -mabi=lp64d -O3 -g" CXXFLAGS="-march=rv64gc -mabi=lp64d -O3 -g"
git init x264
cd x264
git remote add origin https://code.videolan.org/videolan/x264.git
git fetch --depth=1 origin 0480cb05fa188d37ae87e8f4fd8f1aea3711f7ee
git checkout --detach FETCH_HEAD
./configure --prefix=/usr --host="$target" --cross-prefix="$target-" \
  --enable-static --extra-ldflags=-static
make -j 16
make DESTDIR="$PWD/stage" install
file stage/usr/bin/x264
"$target-readelf" -h -A -d stage/usr/bin/x264
qemu-riscv64 stage/usr/bin/x264 --version
```
