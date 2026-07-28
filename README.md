# SM3 软件实现与优化实验

## 实验目标

本项目用于逐步完成 SM3 软件实现，以及基于 SIMD 寄存器和通用寄存器混合的优化实验。目前已经实现平台无关的通用 C 基线、自动化正确性测试、可重复性能基线、x86 AVX2 八消息并行版本，以及 ARM64 NEON 四消息并行版本。

计划平台：

- x86：Windows WSL2（Ubuntu），采用 AVX2；当前已完成八消息并行版本的正确性验证和配对性能测试。
- ARM64：鲲鹏 920；NEON 四路正确性、ASan/UBSan、限定核心反汇编和配对性能测试均已完成。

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

公共头文件、通用 C 实现、x86 AVX2 实现、ARM64 NEON 实现、正确性测试和性能基线已经加入工程。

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

## x86 AVX2 八路实现

AVX2 接口位于 `include/sm3_avx2.h`：`sm3_hash8_avx2` 一次处理八条长度相同的独立消息。向量 lane 0 到 lane 7 分别对应 `messages[0]` 到 `messages[7]`，输出保持相同顺序。该接口支持空消息、任意长度和多分组输入；当前限制是八条消息必须等长。

实现采用跨消息并行布局：A-H 状态、W/W1 消息字以及轮函数的模加、布尔函数、置换和循环移位使用 YMM 整数向量；消息指针、lane 与分组索引、长度、尾部分组构造、大端标量装载、轮常量旋转以及摘要拆分使用通用寄存器和标量逻辑。完整数据分组直接读取，最后只为每个 lane 构造一个或两个填充分组，不复制完整消息。

构建和正确性验证：

```bash
make avx2
make test-avx2
make test-avx2-sanitize
./scripts/run_avx2_tests.sh
```

记录脚本先从源码重建并运行通用测试，再运行普通及 ASan/UBSan AVX2 测试，并检查 AVX2 对象的反汇编。真实结果保存在 `results/x86/avx2_correctness.txt`。

## AVX2 配对性能 benchmark

配对 benchmark 在同一进程中使用同一组八条确定性等长消息，对比两种工作负载：`scalar-batch8` 每次迭代顺序调用八次 `sm3_hash`，`avx2-batch8` 每次迭代调用一次 `sm3_hash8_avx2`。正式 speedup 只比较这两个批量模式，不代表单条消息延迟获得相同加速。

构建和运行：

```bash
make bench-avx2
make run-bench-avx2
SM3_BENCH_CPU=0 ./scripts/run_avx2_benchmark.sh
```

正式实验固定逻辑 CPU 0；脚本也允许通过 `SM3_BENCH_CPU` 指定其他 CPU，但不同 CPU 的结果不应混合作为正式对比。每种模式独立预热和校准，采集 7 个样本并报告中位数；奇数样本先测标量，偶数样本先测 AVX2。MiB/s 按 1024×1024 字节计算，`speedup = AVX2 MiB/s ÷ scalar MiB/s`，并使用 ns/byte 的反向比值交叉验证。

CPU 0 上第二次完整运行的正式结果：

| 每条消息长度 | scalar-batch8 MiB/s | avx2-batch8 MiB/s | speedup |
|---:|---:|---:|---:|
| 64 | 89.958588 | 701.187791 | 7.794562 |
| 1024 | 171.780266 | 1379.452367 | 8.030331 |
| 16384 | 183.184826 | 1450.144054 | 7.916289 |
| 1048576 | 182.933122 | 1438.588878 | 7.864015 |

结果文件：

- `results/x86/avx2_benchmark.txt`：环境、编译命令、原始样本、反汇编和总体结论；
- `results/x86/avx2_benchmark.csv`：两种批量模式的中位性能；
- `results/x86/avx2_speedup.csv`：四个长度的配对 speedup。

两次相同 CPU 运行的 checksum 和 measured fold 完全一致，8 个吞吐量结果的相对差异均未超过 2.5%。WSL、后台负载、动态频率及混合核心调度仍会影响结果；这些数据仅用于本机相同条件下的实现比较，不用于直接比较 x86 与鲲鹏的绝对性能。

## 通用 C 性能基线

通用 benchmark 包含两种模式：

- `single`：每次迭代对一条消息调用一次 `sm3_hash`；
- `scalar-batch8`：每次迭代顺序处理 8 条长度相同、内容不同的消息，用作后续八路实现的标量对照。它不是 SIMD 或并行实现。

构建和直接运行：

```bash
make bench-generic
make run-bench-generic
```

完整记录脚本会先运行正确性测试、重新编译 benchmark、检查二进制指令，再运行 benchmark 并生成 TXT 和 CSV：

```bash
./scripts/run_generic_benchmark.sh
SM3_BENCH_CPU=4 ./scripts/run_generic_benchmark.sh
```

如果 `taskset` 可用，脚本默认绑定逻辑 CPU 0；可以通过 `SM3_BENCH_CPU` 选择其他逻辑 CPU。如果不能绑核，脚本会如实记录并继续运行。

每个案例使用确定性消息、预热、自适应迭代和 7 个独立样本，报告中位耗时、最小耗时、中位 MiB/s（1 MiB = 1024×1024 字节）、中位 ns/byte 和可重复 checksum。计时区间只包含顺序哈希调用，摘要在计时后进行校验。

结果文件：

- `results/x86/generic_benchmark.txt`：环境、命令、原始输出和指令检查；
- `results/x86/generic_benchmark.csv`：适合后续制表或绘图的数据。

当前正式基线默认绑定逻辑 CPU 0。后续 AVX2 必须使用同一逻辑 CPU、同一脚本和尽量相同的测试条件，不应在 generic 与 AVX2 测试之间随意更换 CPU。Intel Core i7-13700H 属于混合核心架构，但 WSL 提供的拓扑与频率字段不一定能够可靠区分 P-core 和 E-core；本次 `lscpu -e` 的 MAXMHZ、MINMHZ 字段不可用。WSL、后台负载和动态频率仍会影响结果，因此数据只用于本机同平台版本间对比，不用于直接比较鲲鹏与 x86 的绝对性能。

当前已完成 AVX2 八路和 ARM64 NEON 四路等长消息实现的正确性验证与配对性能测试；未实现 AVX-512。

## ARM64 远程执行工作流

WSL 是本项目唯一的源码开发端，GitHub 用于提交后的代码同步；鲲鹏 920 仅作为 ARM64 编译和运行节点。远程主机信息通过环境变量提供，不写入 Git 跟踪文件：

```bash
export SM3_ARM64_HOST=<SSH 主机名或配置别名>
export SM3_ARM64_REPO=<可选的远程仓库绝对路径>
export SM3_ARM64_BRANCH=<可选分支，默认为 main>
./scripts/run_remote_arm64_environment.sh
```

`SM3_ARM64_REPO` 未设置时，远程 shell 使用 `$HOME/work/sdu-netsec-practice-lab4-sm3`。占位配置示例位于 `scripts/arm64_remote.env.example`；本地真实配置可放在已忽略的 `.env.arm64` 中，但脚本不会自动读取该文件。

远程脚本要求本地工作区干净且本地 HEAD 已同步到 `origin/<branch>`。它在鲲鹏上检查远程仓库没有修改后，仅使用 `fetch`、分支切换和 `pull --ff-only` 同步代码，校验本地与远程 commit 完全一致，再于仓库外的临时目录运行平台检查并通过 SCP 取回结果。SSH 使用系统默认的主机密钥验证和认证配置。

鲲鹏平台环境、ARM64 通用正确性验证、通用性能基线和 NEON 正确性验证均已完成；相应真实记录位于 `results/arm64/`。

## ARM64 通用正确性验证

`scripts/run_arm64_generic_tests.sh` 用于在鲲鹏上从源码执行 `make clean`、`make test-generic` 和 `make test-generic-sanitize`，并将环境、编译命令、普通测试、ASan/UBSan 结果及各步骤退出状态记录到 `generic_correctness.txt`。

在 WSL 中设置 ARM64 远程环境变量后执行：

```bash
./scripts/run_remote_arm64_generic_tests.sh
```

远程编排脚本要求本地 HEAD 已同步到 `origin/<branch>`，通过 fast-forward 方式同步干净的鲲鹏仓库，验证本地与远程 commit 完全一致，再于仓库外的临时目录运行通用正确性脚本并通过 SCP 取回 `results/arm64/generic_correctness.txt`。测试失败时仍会尽可能取回真实失败日志，并以非零状态退出。

鲲鹏通用 C 正确性测试和 ASan/UBSan 已通过该流程完成真实验证，记录位于 `results/arm64/generic_correctness.txt`。ARM64 通用性能基线和 NEON 正确性验证也已完成。

## ARM64 通用 C 性能基线

`scripts/run_arm64_generic_benchmark.sh` 用于在鲲鹏上先验证通用 C 正确性，再以现有严格警告和 `-O3` 从源码重建通用 benchmark。脚本要求 `taskset` 能把进程固定到指定的在线逻辑 CPU，默认使用 CPU 0，也可以通过 `SM3_BENCH_CPU` 覆盖。

在 WSL 中设置 ARM64 远程环境变量后执行：

```bash
SM3_BENCH_CPU=0 ./scripts/run_remote_arm64_generic_benchmark.sh
```

`scripts/run_remote_arm64_generic_benchmark.sh` 通过 fast-forward 同步干净的鲲鹏仓库，验证本地与远程 commit 一致，在仓库外运行 benchmark，并取回 `results/arm64/generic_benchmark.txt` 和 `results/arm64/generic_benchmark.csv`。正式 NEON 配对测试同样固定逻辑 CPU 0。

`scalar-batch8` 只是八条消息依次调用通用 `sm3_hash` 的标量吞吐记录，不是 NEON 四路实现的公平对照；NEON 正式加速比只比较 `scalar-batch4` 与 `neon-batch4`。

鲲鹏通用 C benchmark 和 NEON 四路配对 benchmark 均已真实运行，正式结果位于 `results/arm64/`。

## ARM64 NEON 四路实现与正确性工作流

NEON 接口位于 `include/sm3_neon.h`：

```c
int sm3_hash4_neon(
    const uint8_t *messages[4],
    size_t len,
    uint8_t digests[4][SM3_DIGEST_SIZE]
);
```

该接口同时处理四条等长消息。向量 lane 0 到 lane 3 分别对应 `messages[0]` 到 `messages[3]`，摘要保持相同顺序；空消息允许四个 lane 指针为 `NULL`，非空消息要求每个指针有效。接口不要求输入对齐，也不复制整条长消息。

实现采用跨消息布局：NEON 向量保存四路 A-H 状态和 W/W1，并执行布尔函数、置换、模加、循环移位和 64 轮压缩；通用寄存器与标量逻辑管理消息地址、lane/分组索引、长度、尾部填充、大端装载、轮常量旋转和摘要拆分。完整分组直接读取，末尾只为每个 lane 构造一个或两个填充分组。

在 aarch64 平台构建和测试：

```bash
make neon
make test-neon
make test-neon-sanitize
./scripts/run_arm64_neon_tests.sh
```

从 WSL 发起远程正确性验证：

```bash
./scripts/run_remote_arm64_neon_tests.sh
```

远程工作流会验证本地、origin 与鲲鹏 commit 一致，在仓库外的临时结果目录运行普通及 sanitizer 测试，并把反汇编证据限定在 NEON 压缩核心。普通测试、ASan/UBSan 和反汇编检查已在鲲鹏通过，真实记录位于 `results/arm64/neon_correctness.txt`。

## ARM64 NEON 四路配对性能 benchmark

配对 benchmark 在同一进程中使用完全相同的四条确定性等长消息：`scalar-batch4` 每次迭代顺序调用四次 `sm3_hash`，`neon-batch4` 每次迭代调用一次 `sm3_hash4_neon`。两种模式每次迭代都处理 `4 × message_bytes` 字节，因此正式加速比只定义为：

```text
speedup = neon-batch4 median MiB/s / scalar-batch4 median MiB/s
```

也会使用 `scalar ns/byte ÷ NEON ns/byte` 交叉验证。该指标比较四条独立消息的批处理吞吐量，不代表单消息延迟获得相同加速。

在 aarch64 平台构建或直接运行：

```bash
make bench-neon
make run-bench-neon
```

从 WSL 发起远程运行：

```bash
SM3_BENCH_CPU=0 ./scripts/run_remote_arm64_neon_benchmark.sh
```

正式实验固定逻辑 CPU 0。记录脚本先运行通用和 NEON 正确性前置测试，以 `-O3` 强制重建 benchmark，校验编译参数隔离与 `sm3_compress4_neon` 限定反汇编，再绑核运行 7 个交替顺序样本。

鲲鹏 CPU 0 上第二次完整运行的正式结果如下：

| 每条消息长度 | scalar-batch4 MiB/s | neon-batch4 MiB/s | speedup |
|---:|---:|---:|---:|
| 64 | 44.860010 | 98.090945 | 2.186601 |
| 1024 | 86.478792 | 191.595059 | 2.215515 |
| 16384 | 91.757133 | 203.637160 | 2.219306 |
| 1048576 | 89.245524 | 203.575395 | 2.281071 |

结果文件：

- `results/arm64/neon_benchmark.txt`：环境、编译命令、原始样本、反汇编和总体结论；
- `results/arm64/neon_benchmark.csv`：两种批量模式的中位性能；
- `results/arm64/neon_speedup.csv`：四个长度的配对 speedup。

两次正式运行的 checksum 和 measured fold 完全一致，所有吞吐量相对差异均低于 0.5%。

该 speedup 是四条独立消息的批处理吞吐加速，不代表单消息延迟改善；结果只用于同一鲲鹏平台上的实现比较，不应与 WSL x86 的绝对吞吐量或八路 AVX2 加速倍数直接比较。

## x86 平台检查

在项目根目录执行：

```bash
./scripts/check_x86_platform.sh
```

脚本会将环境信息输出到终端，并保存到 `results/x86/environment.txt`。脚本只读取系统信息，不安装软件、不修改系统设置，也不运行性能测试。

## 当前 x86 指令集结论

当前检测环境为 x86_64，CPU 的 `/proc/cpuinfo` 标志包含 AVX 和 AVX2，但不包含 AVX-512F。因此，本实验后续的 x86 SIMD 优化选择 AVX2，不选择 AVX-512。

本结论描述当前检测到的平台能力；AVX2 八路和 ARM64 NEON 四路版本均已完成正确性、Sanitizer、限定核心反汇编和配对性能验证。

## 最终正确性与实现验证

通用 C、AVX2 八路和 NEON 四路实现已经形成完整验证链：

- 三个标准向量、流式分块和 0、1、55、56、63、64、65、127、128、129 字节边界测试通过；
- SIMD 测试覆盖不同 lane 消息、标量等价、输出 canary 和非法参数；
- x86 与 ARM64 的通用测试及 SIMD 测试均通过 ASan/UBSan；
- AVX2 限定压缩核心检测到 YMM、显式 AVX2 整数指令和通用寄存器，未检测到 ZMM/AVX-512；
- NEON 限定压缩核心检测到 ASIMD 向量寄存器、ASIMD 整数指令和通用寄存器，未检测到 SVE 或 ARM SM3 专用指令。

## 性能测试方法与公平配对

正式配对 benchmark 使用确定性等长消息，在同一进程、同一消息内存和同一逻辑 CPU 上比较标量与 SIMD。两种模式分别预热和自适应校准，使用 `CLOCK_MONOTONIC_RAW` 采集 7 个样本，奇偶样本交替先后顺序，报告中位数并通过摘要、checksum 和 measured fold 防止运算被删除。

- x86：仅比较顺序处理八条消息的 `scalar-batch8` 与一次八路调用的 `avx2-batch8`；
- ARM64：仅比较顺序处理四条消息的 `scalar-batch4` 与一次四路调用的 `neon-batch4`；
- speedup 使用 SIMD MiB/s 除以对应标量 MiB/s，并以 ns/byte 的反向比值交叉验证。

## 实验限制

- SIMD API 要求同一批次内消息等长，lane 数固定为 AVX2 八路或 NEON 四路；
- 正式 speedup 是多消息批处理吞吐加速，不代表单消息延迟获得相同比例改善；
- ARM 通用 C 源码没有显式 NEON intrinsic 或 ARM 专用编译参数，但 GCC 可能自动生成 ASIMD 指令；
- WSL 后台负载、动态频率和混合核心调度会影响 x86 数据，WSL 与鲲鹏的绝对吞吐量不能用于架构优劣判断；
- 实验未使用 AVX-512、SVE、ARM SM3 专用指令、perf、多线程或系统级性能调优。

## 结果文件索引

- x86 环境：`results/x86/environment.txt`
- x86 通用正确性：`results/x86/generic_correctness.txt`
- x86 通用基线：`results/x86/generic_benchmark.txt`、`results/x86/generic_benchmark.csv`
- x86 AVX2 正确性与反汇编：`results/x86/avx2_correctness.txt`
- x86 AVX2 配对性能：`results/x86/avx2_benchmark.txt`、`results/x86/avx2_benchmark.csv`、`results/x86/avx2_speedup.csv`
- ARM64 环境：`results/arm64/environment.txt`
- ARM64 通用正确性：`results/arm64/generic_correctness.txt`
- ARM64 通用基线：`results/arm64/generic_benchmark.txt`、`results/arm64/generic_benchmark.csv`
- ARM64 NEON 正确性与反汇编：`results/arm64/neon_correctness.txt`
- ARM64 NEON 配对性能：`results/arm64/neon_benchmark.txt`、`results/arm64/neon_benchmark.csv`、`results/arm64/neon_speedup.csv`

报告素材：

- 最终结果汇总：`report/final_results.md`
- 报告章节提纲：`report/report_outline.md`
- 最小截图清单：`report/evidence_checklist.md`
