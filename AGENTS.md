# AGENTS.md

仓库以 Bash 构建脚本为主，另有 `crossbuild/build.py`。入口与示例见 `README.md`；参数以脚本的 `usage()` 和校验逻辑为准。

## 工作边界

- 讨论、评估和制定计划本身不代表实施授权，也不作为已实现功能记录。已授权任务在用户指定范围内自主完成必要修改与验证，不顺带扩展功能。
- 用 `git ls-files` 限定范围，再用 `git grep` 或指定文件的 `rg`；避免递归扫描下载、源码和构建产物。
- 用 `git add -- <具体文件>` 暂存必要改动，临时测试及构建产物不入提交；按要求分别 commit 或 amend，提交信息用中文。
- 保留 `deprecated/` 原样。参数或产物名称变更时，检查批量封装、README 和 `.github/workflows/` 的调用。

## 实现约束

- 复用 `lib.sh` 的公共函数、校验和构建日志；调整默认版本先查 `versions.env`；`run-build-presets.sh` 的显式版本独立维护。
- 命令使用参数数组；编译并发沿用 `-j/--jobs`、`JOBS`，LLVM 链接并发用 `LLVM_LINK_JOBS`；手动值优先，不按自动上限截断。
- 脚本注释和日志用中文；内嵌 musl C 代码用英文。
- 保持 Bash 4.4+ 与 `env-macos.sh` 的运行方式；initramfs 内脚本用 POSIX sh。
- 递归删除前调用 `assert_safe_to_delete`；清理范围限定于本任务指定的目录。
- 保留按归档名缓存、临时路径完成后原子发布，以及 Git origin 校验和本地修改保护。
- 获取锁不保护构建期；GCC 依赖准备、musl 补丁、Git checkout 的源码写操作需隔离。
- Linux 源码共享前须干净且版本固定；其所有 make 使用源码树外、任务独立的 `O=`。历史残留在无任务使用时单独清理，不在构建中对共享源码运行 `mrproper`。
- musl `sprintf` 补丁用于兼容目标与输入重叠；保留动态缓冲区和单次格式化，确保 `%n` 单次执行。
- 保留错误处理差异：native GDB 失败仅警告；binutils/GCC 失败退出；`build.yml` 查询任一版本失败则整组使用 `versions.env`。

## 验证

对每个修改过的 Bash 脚本分别执行 `bash -n`，再按改动选择临时替身或现有测试。现有兼容性检查为 `python3 -B test/test-macos-compat.py`；报告须区分替身验证、真实编译和运行。
