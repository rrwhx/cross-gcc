import recipes


def recipe(PackageDef):
    return recipes.unixbench(PackageDef, "dhrystone", "2.1", "UnixBench Dhrystone 2")


def build(engine, pkg, src, work, dest, result):
    base = src / "UnixBench/src"
    recipes.program(engine, pkg, work, dest, ["-O2", "-static", "-std=gnu89", "-DTIME",
                                              "-DHZ=100", base / "dhry_1.c", base / "dhry_2.c"])
