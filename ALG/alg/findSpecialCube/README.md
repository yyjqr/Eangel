# findSpecialCube —— 完美长方体 GPU 搜索（CUDA / Jetson）

**完美长方体（perfect cuboid）**：三条棱 a、b、c 都是正整数，三条面对角线 √(a²+b²)、√(a²+c²)、√(b²+c²) 是整数，体对角线 √(a²+b²+c²) 也是整数。
满足前三条的叫**欧拉砖**（Euler brick）。完美长方体至今未找到，也未证明不存在。

本程序对一段 u 区间做参数化穷举 + 平方筛，输出所有欧拉砖（及体对角线为整数的完美长方体，若存在）。

## 算法

1. 勾股面参数化：`x = u² − v²`，`y = 2uv`（u > v，gcd(u, v) = 1）
2. 乘尺度因子 `k`，把最长边送进 `[edge_min, edge_max]`
3. 两个共享一条棱的面拼成欧拉砖；判定 `a²+b²+c²` 是否完全平方
4. CUDA kernel + 多线程 host 调度（`--workers`）

## 编译（Jetson Orin，sm_87）

```bash
nvcc -O3 -std=c++17 -arch=sm_87 -Xcompiler -pthread findSpCubeGenCuda.cu -o findSpCubeGenCuda_gpu_V1.2
```

## 运行

```bash
./findSpCubeGenCuda_gpu_V1.2 \
  --u-start=1100001 --u-end=1100009 \
  --v-start=1 --v-end=1100009 \
  --edge-min=600000000000000 --edge-max=900000000000000 \
  --workers=6
```

## 输出

- `EulerBrick_GenResults_cuda.txt`
- `PerfectCuboid_GenResults_cuda.txt`
- `PerfectCuboid_Progress_cuda.txt`

## 备注

- 版本：V1.2（2026-12-13 定稿）—— Brent Pollard-rho 迭代上限修复、168 素数筛表、atomic 优化、blocking sync、flush 优化
- 单卡（Jetson Orin NX）约 260 faces/s；一片 8 个 u ≈ 3.6M faces ≈ 4 小时
- 当前进度（2026-12-23）：53/125 片，189,003,164 faces，欧拉砖 14，完美长方体 0
