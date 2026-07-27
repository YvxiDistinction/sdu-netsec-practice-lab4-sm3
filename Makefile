CC := gcc
CPPFLAGS := -Iinclude
WARNING_FLAGS := -Wall -Wextra -Wpedantic -Wshadow -Wconversion
C_STANDARD := -std=c11
GENERIC_CFLAGS := $(C_STANDARD) $(WARNING_FLAGS) -O2
BENCHMARK_CFLAGS := $(C_STANDARD) $(WARNING_FLAGS) -O3
SANITIZER_CFLAGS := $(C_STANDARD) $(WARNING_FLAGS) -O1 -g3 \
	-fno-omit-frame-pointer -fsanitize=address,undefined
SANITIZER_LDFLAGS := -fsanitize=address,undefined

SOURCES := src/common/sm3.c test/sm3_test.c
BENCHMARK_SOURCES := src/common/sm3.c bench/sm3_bench.c
HEADERS := include/sm3.h
GENERIC_TEST := build/generic/sm3_test
SANITIZER_TEST := build/generic-sanitize/sm3_test
GENERIC_BENCH := build/generic/sm3_bench

.PHONY: generic test-generic test-generic-sanitize bench-generic \
	run-bench-generic clean

generic: $(GENERIC_TEST)

test-generic: $(GENERIC_TEST)
	./$(GENERIC_TEST)

test-generic-sanitize: $(SANITIZER_TEST)
	ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 \
	UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 \
	./$(SANITIZER_TEST)

bench-generic: $(GENERIC_BENCH)

run-bench-generic: $(GENERIC_BENCH)
	./$(GENERIC_BENCH)

$(GENERIC_TEST): $(SOURCES) $(HEADERS)
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(GENERIC_CFLAGS) $(SOURCES) -o $@

$(SANITIZER_TEST): $(SOURCES) $(HEADERS)
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(SANITIZER_CFLAGS) $(SOURCES) \
		$(SANITIZER_LDFLAGS) -o $@

$(GENERIC_BENCH): $(BENCHMARK_SOURCES) $(HEADERS)
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(BENCHMARK_CFLAGS) $(BENCHMARK_SOURCES) -o $@

clean:
	rm -rf -- build
