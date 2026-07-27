# SM3 软件实现与优化实验

## 实验目标

本项目用于逐步完成 SM3 软件实现，以及基于 SIMD 寄存器和通用寄存器混合的优化实验。目前已经实现平台无关的通用 C 基线和自动化正确性测试，尚未实现 SIMD 优化。

计划平台：

- x86：Windows WSL2（Ubuntu），后续采用 AVX2。
- ARM64：鲲鹏 920，后续在对应平台上完成。

## 工程目录

```text
include/          公共头文件
src/common/       通用实现
src/x86/          x86 平台实现
src/arm64/        ARM64 平台实现
test/             正确性测试
bench/            性能测试
scripts/          环境检查和辅助脚本
results/x86/      x86 实验结果
results/arm64/    ARM64 实验结果
report/figures/   报告插图
```

公共头文件、通用 C 实现和正确性测试已经加入工程；仍为空的平台目录使用 `.gitkeep` 保留。

## 通用 C 基线

公共接口位于 `include/sm3.h`：

- `sm3_init`：初始化 SM3 上下文；
- `sm3_update`：流式输入任意长度的数据，可重复分块调用；
- `sm3_final`：完成填充并输出 32 字节摘要；
- `sm3_hash`：一次性计算完整消息摘要。

通用实现位于 `src/common/sm3.c`，仅使用标准 C11，不依赖外部密码库或特定平台指令集。

### 构建与测试

```bash
make generic
make test-generic
make test-generic-sanitize
make clean
```

`test-generic-sanitize` 使用 AddressSanitizer 和 UndefinedBehaviorSanitizer。也可以执行完整记录脚本：

```bash
./scripts/run_generic_tests.sh
```

真实测试输出保存到 `results/x86/generic_correctness.txt`。

### 标准测试向量

正确性测试包含以下独立预期摘要：

- 空消息；
- 字符串 `"abc"`；
- 字符串 `"abcd"` 重复 16 次（64 字节）。

测试还覆盖一次性与流式 API 一致性、多种分块方式、0、1、55、56、63、64、65、127、128、129 字节长度边界，以及 final 输出缓冲区边界。

当前阶段未实现 AVX2、AVX-512、ARM64 或 NEON，也未进行性能测试。

## x86 平台检查

在项目根目录执行：

```bash
./scripts/check_x86_platform.sh
```

脚本会将环境信息输出到终端，并保存到 `results/x86/environment.txt`。脚本只读取系统信息，不安装软件、不修改系统设置，也不运行性能测试。

## 当前 x86 指令集结论

当前检测环境为 x86_64，CPU 的 `/proc/cpuinfo` 标志包含 AVX 和 AVX2，但不包含 AVX-512F。因此，本实验后续的 x86 SIMD 优化选择 AVX2，不选择 AVX-512。

本结论仅描述当前检测到的平台能力，不表示 AVX2 或 ARM64 版本已经实现。
