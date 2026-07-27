# SM3 软件实现与优化实验

## 实验目标

本项目用于逐步完成 SM3 软件实现，以及基于 SIMD 寄存器和通用寄存器混合的优化实验。当前阶段仅完成环境确认和工程初始化，尚未实现 SM3 算法或任何 SIMD 优化。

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

目前目录仅作为后续实验的最小工程骨架；空目录使用 `.gitkeep` 保留。

## x86 平台检查

在项目根目录执行：

```bash
./scripts/check_x86_platform.sh
```

脚本会将环境信息输出到终端，并保存到 `results/x86/environment.txt`。脚本只读取系统信息，不安装软件、不修改系统设置，也不运行性能测试。

## 当前 x86 指令集结论

当前检测环境为 x86_64，CPU 的 `/proc/cpuinfo` 标志包含 AVX 和 AVX2，但不包含 AVX-512F。因此，本实验后续的 x86 SIMD 优化选择 AVX2，不选择 AVX-512。

本结论仅描述当前检测到的平台能力，不表示 SM3、AVX2 或 ARM64 版本已经实现。
