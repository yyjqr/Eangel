---
name: Eangel
description: Embedded vision, video and robotics toolbox — engineering design principles (no visual UI)
---

# Eangel 设计说明（DESIGN.md）

> 格式参考：google-labs-code/design.md 规范（https://github.com/google-labs-code/design.md/blob/main/docs/spec.md）
> 本仓库没有可视化界面，规范里的视觉 token（colors / typography / elevation / shapes / motion）不适用，按规范「可省略无关章节」只保留相关章节；
> 本文件记录**工程侧的设计原则**，供人和 AI 共用。

## Overview

一堆可独立运行的小工具与实验，按主题放在子目录里。目标是「在 Jetson / 树莓派上能直接编译运行」，风格务实：能用现成库就用，不追求抽象和框架化。

## Layout

| 目录 | 内容 |
|:---|:---|
| `ALG/` | 算法：`alg/`（CUDA/OpenCV 小算法）、`math/findSpecialCube/`（欧拉砖 / 完美长方体搜索） |
| `cam/`、`cam10min_OPENCV4/`、`videoRecord/`、`videoShow/` | 摄像头采集、录像、回放（OpenCV / V4L2） |
| `video-research/` | 视频自动化测试（pytest + analyzers） |
| `robot/` | 小车控制、YOLO 推理、RTSP 播放（FFmpeg + Qt） |
| `imu/` | IMU 数据相关 |
| `pySpider/` | 爬虫与站点 |
| `doc/`、`c_cpp_Important_code/`、`deeplearning/` | 资料与学习代码 |

规则：新工具放自己的子目录，至少带一个 README 或 Makefile。

## Components

- **采集层**：OpenCV VideoCapture 或裸 V4L2 ioctl（/dev/video*）
- **编码/流**：GStreamer（test-launch + rtph264pay）、FFmpeg
- **推理**：YOLO（yolov-recog-track 等脚本）
- **算法**：CUDA kernel（ALG/alg/findSpecialCube/findSpCubeGenCuda.cu）
- **测试**：video-research（pytest test_runner / analyzers）

## Do's and Don'ts

**Do**
- 改 C/C++ 前先看该目录的 Makefile / 编译命令，改完实际编译一遍
- Python 脚本尽量只用标准库 + 仓库已有依赖
- 新增依赖时把安装命令写进 README
- 大文件、抓取结果、密钥不提交（见 docs/SECURITY.md）

**Don't**
- 不要一次性重构多个子目录
- 不要引入重型框架（TensorRT 生态除外）或需要联网安装才能编译的依赖
- 不要把设备路径（/dev/video0 等）硬编码到没有参数的函数里——用默认值 + 参数
- 不要把调试输出、临时文件留在仓库里
