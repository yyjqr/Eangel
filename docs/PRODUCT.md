# Product

<!-- impeccable:product-schema 1 -->

> 模板来源：impeccable `init`（https://github.com/pbakaus/impeccable/blob/main/.agent/skills/impeccable/reference/init.md）
> 只记已确认的事实；不写视觉/配色（视觉部分另见 docs/DESIGN.md）。

## Platform

n/a — 本仓库是嵌入式视觉 / 机器人 / AI 工具的代码与资料库，没有可视化界面（非 web / iOS / Android 产品）。

## Stack

C++17 · Python 3 · OpenCV 4 · CUDA 12.6（Jetson sm_87）· GStreamer 1.20 · V4L2 · CMake / Makefile · pytest · Bash

## Users

- 仓库所有者（yyjqr）：在 Jetson Orin NX、树莓派上做摄像头、视频、机器人、AI 自动化
- AI 编码代理（Claude Code / Hermes）：按本文件理解仓库定位与取舍，少凭经验揣测
- 协作者：快速知道每个目录是干什么的

## Product Purpose

沉淀「嵌入式视觉 + 机器人 + AI 自动化」方面能直接跑的代码与资料；每个子目录是一个独立小工具/实验，能编译、能运行、能验证。

## Positioning

不追新框架、不重造轮子：优先复用 OpenCV / V4L2 / GStreamer / CUDA 现成组件；代码以在 Jetson 与树莓派上直接跑起来为准。

## Operating Context

- 主要设备：Jetson Orin NX（aarch64, Ubuntu 22.04, CUDA 12.6）、树莓派 4B
- 无 GUI 的嵌入式/服务器场景居多；采集类脚本依赖 /dev/video* 等设备节点
- 代码常常「写一次、长期复用」：重可读、低依赖

## Capabilities and Constraints

- 能力：摄像头采集与录像（OpenCV / V4L2）、RTSP 推流（GStreamer gst-rtsp-server）、RTSP 播放（FFmpeg + Qt）、YOLO 检测、CUDA 算法（欧拉砖 / 完美长方体搜索，见 ALG/alg/findSpecialCube）、爬虫 + 邮件、板端测试平台（video-research、soc）
- 约束：不引入大依赖；Python 尽量标准库 + 已有库；跨设备（Jetson / Pi / x86）可编译
- 未决：暂无 CI 流水线；测试以脚本与手工验证为主

## Evidence on Hand

- `README.md`（仓库总览）
- `ALG/alg/findSpecialCube/README.md`（CUDA 搜索：编译与运行）
- `video-research/`（视频自动化测试框架）、`~/soc`（板端 tdaemon + pytest 平台）
- 各子目录的 Makefile / requirements.txt

## Product Principles

1. 能跑 > 好看：先保证目标设备上能编译、能跑、能验证
2. 小依赖、单文件优先；确需依赖就把安装方式写清楚
3. 每个子目录自带说明（README / Makefile），不靠口头传承
4. 数据与代码分离；大文件、抓取产物、密钥不进版本库
5. 改动前先读约定：docs/DESIGN.md、docs/SECURITY.md
