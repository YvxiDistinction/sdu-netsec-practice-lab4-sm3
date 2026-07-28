# SM3 软件实现与 SIMD 优化实验报告提纲

## 1. 实验目的

- 说明实现符合标准的通用 C 版 SM3，并在 x86 与 ARM64 上进行跨消息 SIMD 优化的目标。
- 明确优化对象是多条独立等长消息的批处理吞吐量，不是单消息延迟。
- 可引用：`README.md`、`include/sm3.h`、`include/sm3_avx2.h`、`include/sm3_neon.h`。

## 2. SM3 算法原理

- 介绍 256 位摘要、512 位分组、初始向量、消息扩展 W/W1、FF/GG、P0/P1、64 轮压缩和标准填充。
- 说明大端消息解析、模 2^32 加法及 64 位消息比特长度编码。
- 可引用：`src/common/sm3.c`、`test/sm3_test.c`。

## 3. 通用 C 版实现

- 介绍 `sm3_init`、`sm3_update`、`sm3_final` 和 `sm3_hash`，以及流式处理和多分组支持。
- 说明不依赖主机字节序、未对齐转换、外部密码库或平台指令集。
- 可引用：`include/sm3.h`、`src/common/sm3.c`、`results/x86/generic_correctness.txt`、`results/arm64/generic_correctness.txt`。

## 4. SIMD 优化总体设计

- 解释“一个 SIMD lane 对应一条独立消息”的跨消息并行布局。
- 说明只支持同一批次内消息等长，lane 与输入/摘要索引保持一一对应。
- 对比 x86 八路 AVX2 与 ARM64 四路 NEON 的 lane 数和向量宽度。
- 可引用：`include/sm3_avx2.h`、`include/sm3_neon.h`、`src/x86/sm3_avx2.c`、`src/arm64/sm3_neon.c`。

## 5. x86 AVX2 八路实现

- 介绍 `sm3_hash8_avx2`、八路状态布局、消息扩展和压缩轮的 YMM 整数运算。
- 说明完整分组直接读取，尾部仅构造必要的填充分组。
- 可引用：`include/sm3_avx2.h`、`src/x86/sm3_avx2.c`、`test/sm3_avx2_test.c`。

## 6. ARM64 NEON 四路实现

- 介绍 `sm3_hash4_neon`、四路状态布局及 NEON 整数向量实现。
- 说明空消息参数约定、lane 映射、尾部填充与摘要拆分。
- 可引用：`include/sm3_neon.h`、`src/arm64/sm3_neon.c`、`test/sm3_neon_test.c`。

## 7. SIMD 与通用寄存器混合设计

- SIMD 寄存器负责 A-H 状态、W/W1、布尔函数、置换、循环移位和模加。
- 通用寄存器与标量逻辑负责消息地址、lane/分组索引、长度、填充、大端装载、轮常量处理和摘要输出。
- 结合限定核心反汇编说明两类寄存器同时参与。
- 可引用：`src/x86/sm3_avx2.c`、`src/arm64/sm3_neon.c`、`results/x86/avx2_correctness.txt`、`results/arm64/neon_correctness.txt`。

## 8. 正确性验证方案

- 列出空消息、`"abc"`、`"abcd"` 重复 16 次三个标准向量。
- 说明流式分块、边界长度、lane 映射、标量等价、输出 canary 和非法参数测试。
- 说明 benchmark 测速前及每个样本后的摘要校验、checksum 和 measured fold。
- 可引用：`test/sm3_test.c`、`test/sm3_avx2_test.c`、`test/sm3_neon_test.c`、四份 correctness 记录。

## 9. 实验平台与编译环境

- x86：WSL2、Intel Core i7-13700H、x86_64、GCC 13.3.0、AVX2 可用、AVX-512F 不可用。
- ARM64：Kunpeng-920、aarch64、64 个逻辑 CPU、GCC 11.4.0、asimd 可用。
- 可引用：`results/x86/environment.txt`、`results/arm64/environment.txt`。

## 10. 性能测试方法

- 说明确定性等长消息、同进程共享输入、独立预热与校准、7 个样本、中位数和最小值。
- 说明 `CLOCK_MONOTONIC_RAW`、CPU 0 绑核、奇偶样本交替顺序以及 MiB/s、ns/byte 定义。
- 公平配对仅为 `scalar-batch8` 对 `avx2-batch8`、`scalar-batch4` 对 `neon-batch4`。
- 可引用：`bench/sm3_avx2_bench.c`、`bench/sm3_neon_bench.c`、两份正式 benchmark TXT。

## 11. x86 实验结果与分析

- 使用正式 CSV 展示四个消息长度的标量、AVX2 吞吐量与 speedup。
- 分析约 7.8–8.0× 的八消息批处理吞吐加速及短消息/长消息差异。
- 可引用：`results/x86/avx2_benchmark.csv`、`results/x86/avx2_speedup.csv`、`report/final_results.md`。

## 12. ARM64 实验结果与分析

- 使用正式 CSV 展示四个消息长度的标量、NEON 吞吐量与 speedup。
- 分析约 2.2× 的四消息批处理吞吐加速。
- 说明通用 C 基线没有显式 NEON intrinsic 或 ARM 专用编译参数，但 GCC 可能自动生成 ASIMD 指令。
- 可引用：`results/arm64/generic_benchmark.txt`、`results/arm64/neon_benchmark.csv`、`results/arm64/neon_speedup.csv`。

## 13. AVX2 与 NEON 结果的正确解释

- 两个平台只能分别比较各自公平配对中的 SIMD 与标量实现。
- AVX2 为八路、NEON 为四路，不能直接用加速倍数给两种架构或实现排名。
- 批处理吞吐加速不等于单消息延迟改善，也不能直接比较 WSL 与鲲鹏的绝对吞吐量。
- 可引用：`results/x86/avx2_speedup.csv`、`results/arm64/neon_speedup.csv`、`report/final_results.md`。

## 14. 实验局限

- 等长消息和固定 lane 数限制；未实现变长 lane 调度或多线程。
- WSL 后台负载、动态频率和混合核心调度会影响 x86 测量。
- ARM 通用 C 可能包含编译器自动向量化；实验没有关闭所有自动向量化。
- 未使用 AVX-512、SVE、ARM SM3 专用指令、perf 或系统级性能调优。
- 可引用：两份 environment 记录、两份正式 benchmark TXT。

## 15. 总结

- 总结通用 C、AVX2 八路和 NEON 四路实现及其完整验证链。
- 概括两个平台各自的批处理吞吐收益，同时重申公平比较边界。
- 可引用：`README.md`、`report/final_results.md`、`report/evidence_checklist.md`。
