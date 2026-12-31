/* 静态入口从自身位置查找 glibc，保留调用者的路径供 Python 识别虚拟环境。 */
#define _GNU_SOURCE
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define RUNTIME "/../lib/python-runtime/"

/* venv 默认用符号链接，只有 --copies 的独立副本需要读取原解释器目录。 */
static void find_home(char *bin)
{
    char path[PATH_MAX], line[PATH_MAX + 16];
    if (snprintf(path, sizeof(path), "%s" RUNTIME LOADER_NAME, bin) < PATH_MAX &&
        access(path, X_OK) == 0)
        return;
    if (snprintf(path, sizeof(path), "%s/../pyvenv.cfg", bin) >= PATH_MAX)
        return;
    FILE *cfg = fopen(path, "r");
    if (!cfg)
        return;
    while (fgets(line, sizeof(line), cfg)) {
        if (strncmp(line, "home = /", 8) == 0) {
            char *home = line + 7;
            home[strcspn(home, "\r\n")] = '\0';
            if (strlen(home) < PATH_MAX)
                strcpy(bin, home);
            break;
        }
    }
    fclose(cfg);
}

int main(int argc, char **argv)
{
    char bin[PATH_MAX], *loader, *python;
    ssize_t n = readlink("/proc/self/exe", bin, sizeof(bin));
    if (n < 0 || n >= PATH_MAX) {
        if (n >= PATH_MAX) errno = ENAMETOOLONG;
        perror("python3: /proc/self/exe");
        return 127;
    }
    bin[n] = '\0';
    *strrchr(bin, '/') = '\0';
    find_home(bin);

    char **args = calloc((size_t)argc + 7, sizeof(*args));
    if (!args ||
        asprintf(&loader, "%s" RUNTIME LOADER_NAME, bin) < 0 ||
        asprintf(&python, "%s" RUNTIME "python3", bin) < 0) {
        perror("python3");
        return 127;
    }
    args[0] = loader;
    args[1] = "--inhibit-cache";
    args[2] = "--library-path";
    args[3] = "$ORIGIN";
    args[4] = "--argv0";
    args[5] = argv[0];
    args[6] = python;
    memcpy(args + 7, argv + 1, (size_t)argc * sizeof(*argv));
    execv(loader, args);
    perror(loader);
    return 127;
}
