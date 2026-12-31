import recipes


def recipe(PackageDef):
    return recipes.unixbench(PackageDef, "whetstone", "357c27188a54", "UnixBench 双精度 Whetstone", "UnixBench/src/whets.c")


def build(engine, pkg, src, work, dest, result):
    base = src / "UnixBench/src"
    recipes.program(engine, pkg, work, dest, ["-O2", "-static", "-std=gnu89", "-DTIME",
                                              "-DDP", "-DGTODay", "-DUNIXBENCH", base / "whets.c", "-lm"])
