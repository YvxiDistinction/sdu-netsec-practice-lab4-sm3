CC := gcc
CPPFLAGS := -Iinclude
WARNING_FLAGS := -Wall -Wextra -Wpedantic -Wshadow -Wconversion
C_STANDARD := -std=c11
GENERIC_CFLAGS := $(C_STANDARD) $(WARNING_FLAGS) -O2
BENCHMARK_CFLAGS := $(C_STANDARD) $(WARNING_FLAGS) -O3
AVX2_BENCHMARK_OBJECT_CFLAGS := $(BENCHMARK_CFLAGS) -mavx2
AVX2_CFLAGS := $(C_STANDARD) $(WARNING_FLAGS) -O2
AVX2_OBJECT_CFLAGS := $(AVX2_CFLAGS) -mavx2
NEON_CFLAGS := $(C_STANDARD) $(WARNING_FLAGS) -O2
NEON_OBJECT_CFLAGS := $(NEON_CFLAGS) -march=armv8-a+simd
NEON_BENCHMARK_OBJECT_CFLAGS := $(BENCHMARK_CFLAGS) -march=armv8-a+simd
SANITIZER_CFLAGS := $(C_STANDARD) $(WARNING_FLAGS) -O1 -g3 \
	-fno-omit-frame-pointer -fsanitize=address,undefined
AVX2_SANITIZER_OBJECT_CFLAGS := $(SANITIZER_CFLAGS) -mavx2
NEON_SANITIZER_OBJECT_CFLAGS := $(SANITIZER_CFLAGS) -march=armv8-a+simd
SANITIZER_LDFLAGS := -fsanitize=address,undefined

SOURCES := src/common/sm3.c test/sm3_test.c
BENCHMARK_SOURCES := src/common/sm3.c bench/sm3_bench.c
HEADERS := include/sm3.h
GENERIC_TEST := build/generic/sm3_test
SANITIZER_TEST := build/generic-sanitize/sm3_test
GENERIC_BENCH := build/generic/sm3_bench
AVX2_TEST := build/avx2/sm3_avx2_test
AVX2_OBJECTS := build/avx2/sm3.o build/avx2/sm3_avx2.o \
	build/avx2/sm3_avx2_test.o
AVX2_SANITIZER_TEST := build/avx2-sanitize/sm3_avx2_test
AVX2_SANITIZER_OBJECTS := build/avx2-sanitize/sm3.o \
	build/avx2-sanitize/sm3_avx2.o \
	build/avx2-sanitize/sm3_avx2_test.o
AVX2_BENCH := build/avx2-bench/sm3_avx2_bench
AVX2_BENCH_OBJECTS := build/avx2-bench/sm3.o \
	build/avx2-bench/sm3_avx2.o build/avx2-bench/sm3_avx2_bench.o
NEON_TEST := build/neon/sm3_neon_test
NEON_OBJECTS := build/neon/sm3.o build/neon/sm3_neon.o \
	build/neon/sm3_neon_test.o
NEON_SANITIZER_TEST := build/neon-sanitize/sm3_neon_test
NEON_SANITIZER_OBJECTS := build/neon-sanitize/sm3.o \
	build/neon-sanitize/sm3_neon.o build/neon-sanitize/sm3_neon_test.o
NEON_BENCH := build/neon-bench/sm3_neon_bench
NEON_BENCH_OBJECTS := build/neon-bench/sm3.o \
	build/neon-bench/sm3_neon.o build/neon-bench/sm3_neon_bench.o

.PHONY: generic test-generic test-generic-sanitize bench-generic \
	run-bench-generic avx2 test-avx2 test-avx2-sanitize bench-avx2 \
	run-bench-avx2 neon test-neon test-neon-sanitize bench-neon \
	run-bench-neon clean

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

avx2: $(AVX2_TEST)

test-avx2: $(AVX2_TEST)
	./$(AVX2_TEST)

test-avx2-sanitize: $(AVX2_SANITIZER_TEST)
	ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 \
	UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 \
	./$(AVX2_SANITIZER_TEST)

bench-avx2: $(AVX2_BENCH)

run-bench-avx2: $(AVX2_BENCH)
	./$(AVX2_BENCH)

neon: $(NEON_TEST)

test-neon: $(NEON_TEST)
	./$(NEON_TEST)

test-neon-sanitize: $(NEON_SANITIZER_TEST)
	ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 \
	UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 \
	./$(NEON_SANITIZER_TEST)

bench-neon: $(NEON_BENCH)

run-bench-neon: $(NEON_BENCH)
	./$(NEON_BENCH)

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

$(AVX2_TEST): $(AVX2_OBJECTS)
	$(CC) $(AVX2_CFLAGS) $(AVX2_OBJECTS) -o $@

build/avx2/sm3.o: src/common/sm3.c include/sm3.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(AVX2_CFLAGS) -c $< -o $@

build/avx2/sm3_avx2.o: src/x86/sm3_avx2.c include/sm3.h include/sm3_avx2.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(AVX2_OBJECT_CFLAGS) -c $< -o $@

build/avx2/sm3_avx2_test.o: test/sm3_avx2_test.c include/sm3.h \
	include/sm3_avx2.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(AVX2_CFLAGS) -c $< -o $@

$(AVX2_SANITIZER_TEST): $(AVX2_SANITIZER_OBJECTS)
	$(CC) $(SANITIZER_CFLAGS) $(AVX2_SANITIZER_OBJECTS) \
		$(SANITIZER_LDFLAGS) -o $@

build/avx2-sanitize/sm3.o: src/common/sm3.c include/sm3.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(SANITIZER_CFLAGS) -c $< -o $@

build/avx2-sanitize/sm3_avx2.o: src/x86/sm3_avx2.c include/sm3.h \
	include/sm3_avx2.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(AVX2_SANITIZER_OBJECT_CFLAGS) -c $< -o $@

build/avx2-sanitize/sm3_avx2_test.o: test/sm3_avx2_test.c include/sm3.h \
	include/sm3_avx2.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(SANITIZER_CFLAGS) -c $< -o $@

$(AVX2_BENCH): $(AVX2_BENCH_OBJECTS)
	$(CC) $(BENCHMARK_CFLAGS) $(AVX2_BENCH_OBJECTS) -o $@

build/avx2-bench/sm3.o: src/common/sm3.c include/sm3.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(BENCHMARK_CFLAGS) -c $< -o $@

build/avx2-bench/sm3_avx2.o: src/x86/sm3_avx2.c include/sm3.h \
	include/sm3_avx2.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(AVX2_BENCHMARK_OBJECT_CFLAGS) -c $< -o $@

build/avx2-bench/sm3_avx2_bench.o: bench/sm3_avx2_bench.c include/sm3.h \
	include/sm3_avx2.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(BENCHMARK_CFLAGS) -c $< -o $@

$(NEON_TEST): $(NEON_OBJECTS)
	$(CC) $(NEON_CFLAGS) $(NEON_OBJECTS) -o $@

build/neon/sm3.o: src/common/sm3.c include/sm3.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(NEON_CFLAGS) -c $< -o $@

build/neon/sm3_neon.o: src/arm64/sm3_neon.c include/sm3.h \
	include/sm3_neon.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(NEON_OBJECT_CFLAGS) -c $< -o $@

build/neon/sm3_neon_test.o: test/sm3_neon_test.c include/sm3.h \
	include/sm3_neon.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(NEON_CFLAGS) -c $< -o $@

$(NEON_SANITIZER_TEST): $(NEON_SANITIZER_OBJECTS)
	$(CC) $(SANITIZER_CFLAGS) $(NEON_SANITIZER_OBJECTS) \
		$(SANITIZER_LDFLAGS) -o $@

build/neon-sanitize/sm3.o: src/common/sm3.c include/sm3.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(SANITIZER_CFLAGS) -c $< -o $@

build/neon-sanitize/sm3_neon.o: src/arm64/sm3_neon.c include/sm3.h \
	include/sm3_neon.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(NEON_SANITIZER_OBJECT_CFLAGS) -c $< -o $@

build/neon-sanitize/sm3_neon_test.o: test/sm3_neon_test.c include/sm3.h \
	include/sm3_neon.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(SANITIZER_CFLAGS) -c $< -o $@

$(NEON_BENCH): $(NEON_BENCH_OBJECTS)
	$(CC) $(BENCHMARK_CFLAGS) $(NEON_BENCH_OBJECTS) -o $@

build/neon-bench/sm3.o: src/common/sm3.c include/sm3.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(BENCHMARK_CFLAGS) -c $< -o $@

build/neon-bench/sm3_neon.o: src/arm64/sm3_neon.c include/sm3.h \
	include/sm3_neon.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(NEON_BENCHMARK_OBJECT_CFLAGS) -c $< -o $@

build/neon-bench/sm3_neon_bench.o: bench/sm3_neon_bench.c include/sm3.h \
	include/sm3_neon.h
	@mkdir -p $(dir $@)
	$(CC) $(CPPFLAGS) $(BENCHMARK_CFLAGS) -c $< -o $@

clean:
	rm -rf -- build
