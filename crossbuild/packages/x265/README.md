# x265

仓库根目录一键构建

```bash
./crossbuild/build.py x265 --toolchain riscv64-gcc16 --profile rv64gc -j 16
```

## 手动交叉编译

在空目录启动 Bash，按实际安装位置修改工具链路径。QEMU 用于功能检查。

```bash
set -e
target=riscv64-linux-gnu
export PATH="$HOME/cross-gcc/cross-$target/bin:$PATH"
export CC="$target-gcc" CXX="$target-g++" AR="$target-ar" RANLIB="$target-ranlib"
export CFLAGS="-march=rv64gc -mabi=lp64d -O3 -g" CXXFLAGS="-march=rv64gc -mabi=lp64d -O3 -g"
git init x265
cd x265
git remote add origin https://bitbucket.org/multicoreware/x265_git.git
git fetch --depth=1 origin b81f650e21e8aacbe6a9ad04ce14aefc05b932c0
git checkout --detach FETCH_HEAD
cmake -S source -B build -DCMAKE_INSTALL_PREFIX=/usr \
  -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=riscv64 \
  -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" \
  -DCMAKE_SYSROOT="$("$CC" -print-sysroot)" \
  -DENABLE_SHARED=OFF -DBUILD_SHARED_LIBS=OFF -DENABLE_RVV=OFF \
  -DSTATIC_LINK_CRT=ON -DCMAKE_EXE_LINKER_FLAGS=-static
cmake --build build -j 16
DESTDIR="$PWD/stage" cmake --install build
file stage/usr/bin/x265
"$target-readelf" -h -A -d stage/usr/bin/x265
qemu-riscv64 stage/usr/bin/x265 --version
```
