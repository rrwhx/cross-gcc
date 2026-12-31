# 同一批测试程序共享公共对象，由 make 按 -j 预算调度。
common := lib_mem.o lib_timing.o lib_stats.o lib_debug.o lib_sched.o getopt.o
flags := -O2 -std=gnu99 -DHAVE_SCHED_SETAFFINITY

$(common): %.o: bench/%.c
	$(CC) $(flags) -c $< -o $@

%: bench/%.c $(common)
	$(CC) $(flags) -static $^ -lm -o $@
