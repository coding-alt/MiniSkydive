<div align="center">
  <a href="https://miniskydive.github.io"><img src="assets/banner.png" width="100%" alt="MiniSkydive — 对 OpenAI Skydive 的开源探索" /></a>
  <p><strong>You Speak, I Act</strong> — 开源的 Skydive 风格桌面 Agent（纯原生 Swift 实现）</p>

  <p>
    <a href="https://github.com/coding-alt/MiniSkydive/releases/latest"><img src="https://img.shields.io/badge/App-macOS%2014%2B%20(.dmg)-0ea5e9?style=flat-square&logo=apple&logoColor=white" alt="macOS App (.dmg)" /></a>
    <a href="#开放模型配置url--model--token"><img src="https://img.shields.io/badge/API-OpenAI--Compatible-334155?style=flat-square" alt="OpenAI-Compatible API" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache%202.0-475569?style=flat-square" alt="Apache-2.0 License" /></a>
  </p>

  <p>
    <a href="README.md">English</a> &nbsp;|&nbsp; <strong>简体中文</strong>
  </p>
</div>

<p align="center">
  [<a href="https://miniskydive.github.io">🌐 项目主页</a>] &nbsp;|&nbsp; [<a href="https://youtu.be/d3icdHYXgNI">📽️ 演示视频（中文）</a>] &nbsp;|&nbsp; [<a href="https://youtu.be/8TUHeB0NAtU">📽️ Demo Video (English)</a>]
</p>
<p align="center">
  <a href="https://youtu.be/d3icdHYXgNI"><img src="assets/demo.gif" alt="MiniSkydive 演示动图" width="100%" /></a>
</p>

<br />

<p align="center">
  <img src="assets/framework.zh-CN.svg" alt="MiniSkydive 核心能力" width="100%" />
</p>

<br />

## 纯原生 Swift 架构

MiniSkydive 已全面迁移为 **纯原生 Swift macOS 应用**：

- **无 Python 依赖**：应用内直接运行完整推理引擎，不再需要 Python、虚拟环境、首次启动运行时准备或 `setup_runtime.sh`。
- **无后端进程**：不启动独立的本地后端服务，也不监听/依赖任何 HTTP 或 WebSocket 端口（旧版 `127.0.0.1:8790` 已移除）。
- **全中文界面**：菜单、设置、状态、提示与脚本输出均已汉化，保持 Material Design 3 风格。

内置能力全部由 Swift 原生框架实现：

| 能力 | 原生实现 |
| :--- | :--- |
| 界面 | SwiftUI（Google Material Design 3 风格，全中文） |
| 屏幕捕获与变化检测 | ScreenCaptureKit + 原生帧差估计 |
| 麦克风采集 | AVAudioEngine（24 kHz 单声道 PCM，支持 AEC） |
| 默认语音识别（ASR） | Apple 原生 Speech Framework（`SFSpeechRecognizer`） |
| 可选在线语音识别 | OpenAI 兼容 ASR 接口 |
| 任务规划与反思 | 进程内 `SkyDiveRuntime` + 流式 LLM 客户端 |
| 桌面操作执行 | 原生 Quartz（CGEvent）/ Accessibility |
| 屏幕墨迹与字幕 | Metal 渲染 + 原生 Overlay |
| 历史与记忆 | 本地 `HistoryStore` + 共享 KV 缓存记忆 |
| 配置持久化 | UserDefaults + macOS 钥匙串 |

## 功能特性

- **实时流式交互（话未说完先动手）**：持续监听语音与屏幕变化——话没说完即可提前开始动作，屏幕出现新状态自动触发响应，随时开口就能打断。
- **快执行 + 慢思考**：快模式跳过思维链，直接执行桌面操作与实时回复；慢思考模式负责检查任务是否真正完成、回溯历史画面与调用命令行工具，且思考期间后台持续记录屏幕变化。
- **Computer Memory（跨软件长程记忆）**：打破软件壁垒，电脑上访问过的网页、本地文件、文档、聊天、终端与 IDE 内容都能按时间段随时回溯。

<br />

## 开放模型配置（URL / Model / Token）

全面兼容**任意 OpenAI 格式的视觉大模型与语音识别（ASR）接口**，直接在应用内配置 **API Base URL**、**Model** 与 **API Token**：

| 配置方式 | 使用方法 |
| :--- | :--- |
| **macOS App 界面** | 点击悬浮栏的钥匙图标（或 **设置 → 模型设置**）→ 填写接口地址、模型名称与密钥 → **保存**（立即生效，无需重启） |

> **模型配置说明：**
> - **视觉推理大模型**：所选模型**必须支持视觉/图像输入**（兼容 OpenAI `/v1/chat/completions` 的 `image_url` 多模态格式）。
> - **语音识别（ASR）**：**默认使用 Apple 原生语音识别（macOS Speech Framework / `SFSpeechRecognizer`）**，在应用内直接完成中文流式转写（中间结果 + 最终结果），**无需下载本地模型、无需 ASR API Key**。如希望使用在线识别服务，可在应用界面（**设置 → 模型设置 → 语音识别** 或悬浮栏模型面板）切换为 **在线 OpenAI 兼容 ASR**，填写接口地址、模型与独立 ASR Key（例如 [硅基流动 SiliconFlow](https://cloud.siliconflow.cn) 的 `FunAudioLLM/SenseVoiceSmall`）。
> - 保存后的模型配置写入本机 `UserDefaults`，密钥保存在 **macOS 钥匙串**（`ai.miniskydive.app.credentials`），不会写入代码仓库。

<br />

## 快速开始

**方式一 · 直接下载 macOS `.dmg` 安装包（Apple Silicon，macOS 14+）**

前往 [GitHub Releases](https://github.com/coding-alt/MiniSkydive/releases/latest) 下载 [**`MiniSkydive-macOS-arm64.dmg`**](https://github.com/coding-alt/MiniSkydive/releases/latest/download/MiniSkydive-macOS-arm64.dmg)，将 `MiniSkydive.app` 拖入 **应用程序（Applications）** 打开即可使用（无需任何运行时准备）。

**方式二 · 从源码编译运行**

**环境要求：** macOS 14+（推荐 Apple Silicon）、Xcode Command Line Tools（`xcode-select --install`）、Swift 5.9+（仅用于构建原生应用），以及任意**支持视觉输入**的 OpenAI 兼容大模型 API。

```bash
git clone https://github.com/coding-alt/MiniSkydive.git
cd MiniSkydive

# 1. 一键构建原生 macOS 应用（纯 Swift，不涉及 Python）
./install.sh

# 2. 启动 MiniSkydive
./start_app.sh
```

首次启动后，点击悬浮栏的钥匙图标（或进入「设置 → 模型设置」）填写接口地址、模型名称与密钥即可。

> 首次启动请在 **系统设置 → 隐私与安全性** 中授予 `MiniSkydive` 的 **麦克风**、**语音识别**、**辅助功能** 和 **屏幕录制** 权限。（如下载的 `.dmg` 首次打开被系统拦截，右键点击 App 选择 **打开** 即可。）
>
> 本机反复重新打包时，先运行一次 `./app/scripts/setup_dev_cert.sh` 创建固定的 `Skydive-Agent Dev` 签名证书。之后 `bundle.sh` 会自动复用它，macOS 会把每次重新构建都当成同一个应用，不会重复申请权限。对外分发请使用自己的 `Developer ID Application` 证书签名并公证。

<br />

## 快捷键与常用命令

| 快捷键 | 功能 | 命令 | 说明 |
| :--- | :--- | :--- | :--- |
| `Esc` | 清除屏幕标注并退出绘画模式，或中止当前任务 | `./start_app.sh` | 启动 MiniSkydive 桌面助手 |
| `Esc × 2` | 暂停 / 恢复监听 | `./start_app.sh doctor` | 检查应用签名、包结构与运行状态 |
| `⌃Space` | 静音 / 恢复麦克风 | `./start_app.sh stop` | 停止 MiniSkydive |
| `⌥Space` | 显示 / 隐藏控制面板 | `./start_app.sh build` | 重新构建原生应用 |
| `⌥D` | 开启 / 退出屏幕绘画模式 | `./app/scripts/bundle.sh` | 构建 `MiniSkydive.app` |
| — | — | `./app/scripts/package_dmg.sh` | 打包发布用 `.dmg` 并输出 SHA-256 |
| — | — | `./app/scripts/setup_dev_cert.sh` | 创建本机固定签名证书（只需运行一次） |

点击悬浮栏上的画笔图标（或按 `⌥D`），即可开启 Metal 屏幕绘画、切换画笔与荧光笔、更改颜色、清除墨迹，或按需开启将回复同步到底部字幕条。显式 `caption` 指令始终通过底部字幕条呈现，默认保留原有悬浮栏回复卡片交互。

试试说「在屏幕上圈出这个按钮」来标注屏幕，或者说「在 Freeform 里画一个圆」来操作画板。说「清除涂鸦」即可清除屏幕标注。

<br />

## 致谢

衷心感谢 **SkyDive** 在 macOS 桌面操控、原生悬浮交互设计与桌面智能体架构方面提供的优秀工作与启发。

## 开源协议

本项目基于 [Apache-2.0 License](LICENSE) 开源。
