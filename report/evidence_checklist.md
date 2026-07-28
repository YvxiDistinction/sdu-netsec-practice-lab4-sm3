# 实验报告最小截图清单

截图只保留能够直接证明平台能力、正确性、指令实现和正式性能结果的八项证据。Git 同步、提交历史和中间调试日志不单独截图。

## 1. x86 环境与 AVX2 支持

- 来源：`results/x86/environment.txt`
- 关键行：WSL2、`uname -m: x86_64`、Intel Core i7-13700H、`avx2: supported`、`avx512f: not supported`、GCC 13.3.0。
- 证明：x86 实验平台身份及选择 AVX2 而非 AVX-512 的实际依据。

## 2. x86 通用和 AVX2 正确性

- 来源：`results/x86/generic_correctness.txt`、`results/x86/avx2_correctness.txt`
- 关键行：通用标准向量与边界测试总 PASS、ASan/UBSan 成功、`AVX2 correctness tests: PASS`、最终 `Overall Conclusion: PASS`。
- 证明：通用实现回归、八路 AVX2 等价性和内存/未定义行为检查均通过。

## 3. AVX2 核心反汇编

- 来源：`results/x86/avx2_correctness.txt`
- 关键行：`sm3_compress8`、YMM 寄存器 yes、显式 AVX2 整数指令 yes、通用寄存器 yes、ZMM/AVX-512 no。
- 证明：限定压缩核心确实采用 AVX2 SIMD 与通用寄存器混合实现，且没有 AVX-512。

## 4. AVX2 性能与 speedup

- 来源：`results/x86/avx2_benchmark.txt`、`results/x86/avx2_speedup.csv`
- 关键行：CPU 0 绑核、`scalar-batch8`/`avx2-batch8` 的正式 RESULT、四行 speedup、CSV 校验 PASS、最终 PASS。
- 证明：八消息公平配对的真实批处理吞吐量和约 7.8–8.0× 加速。

## 5. ARM64 环境与 asimd 支持

- 来源：`results/arm64/environment.txt`
- 关键行：`uname -m: aarch64`、Kunpeng-920、64 个逻辑 CPU、Features 中的 `asimd`、GCC 11.4.0、平台结论四项 yes。
- 证明：ARM64 实验平台和 NEON/Advanced SIMD 执行能力。

## 6. ARM64 通用和 NEON 正确性

- 来源：`results/arm64/generic_correctness.txt`、`results/arm64/neon_correctness.txt`
- 关键行：通用测试与 sanitizer 成功、两处 `PASS: all NEON SM3 correctness tests`、最终 `Overall Conclusion: PASS`。
- 证明：鲲鹏上的通用回归、四路 NEON 等价性及 ASan/UBSan 验证均通过。

## 7. NEON 核心反汇编

- 来源：`results/arm64/neon_correctness.txt`
- 关键行：`sm3_compress4_neon`、V/Q 寄存器 yes、ASIMD 整数指令 yes、通用寄存器 yes、SVE no、ARM SM3 扩展 no。
- 证明：限定压缩核心采用 NEON/ASIMD 与通用寄存器混合实现，未使用 SVE 或 ARM SM3 专用指令。

## 8. NEON 性能与 speedup

- 来源：`results/arm64/neon_benchmark.txt`、`results/arm64/neon_speedup.csv`
- 关键行：CPU 0 绑核、`scalar-batch4`/`neon-batch4` 的正式 RESULT、四行 speedup、checksum/measured-fold 校验 PASS、最终 PASS。
- 证明：四消息公平配对的真实批处理吞吐量和约 2.2× 加速。
