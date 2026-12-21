<div align="center">

# MiniSkydive

**你说，我来操作。**

纯原生 Swift 打造的 macOS 桌面 AI 助手：听懂你的语音、看懂当前屏幕，并直接帮你完成操作。

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B%20(.dmg)-0ea5e9?style=flat-square&logo=apple&logoColor=white)](https://github.com/coding-alt/MiniSkydive/releases/latest)
[![OpenAI-Compatible API](https://img.shields.io/badge/API-OpenAI--Compatible-334155?style=flat-square)](https://github.com/coding-alt/MiniSkydive/releases/latest)
[![License](https://img.shields.io/badge/License-Apache%202.0-475569?style=flat-square)](LICENSE)

</div>

## 项目简介

MiniSkydive 是一款常驻 macOS 菜单栏的桌面智能体（Desktop Agent）。它会持续观察屏幕、聆听语音或接收文字指令，理解你的需求后直接操作鼠标与键盘，帮你打开应用和网页、搜索资料、操作软件、玩游戏，或在屏幕上直接标注与绘制，并通过悬浮气泡或字幕回复你。

应用采用 **100% 原生 Swift** 实现：推理引擎直接运行在应用进程内，无需 Python、无需单独的后端服务，也不监听任何本地端口。界面遵循 Google Material Design 3 风格，全中文交互。

## 核心特性

- **实时语音 + 屏幕感知**：持续监听语音与屏幕变化；话还没说完就可以提前开始动作，屏幕状态变化会自动触发响应，随时开口即可打断。
- **快速执行 + 规划校验**：快动作请求自动关闭深度思考，单步首字延迟约 1 秒；任何涉及桌面操作或应用内任务的完成声明都会先经过轻量校验，确认屏幕上的实际结果后才标记完成，避免“没做成却说完成”。
- **零模型即时指令**：打开应用/网站、滚动翻页、按键、点击、输入文本等确定性操作无需调用模型，毫秒级完成。
- **结构化回复卡片**：自动识别编号列表、要点与小标题，使用易读字号与分级排版；回答常驻屏幕直到手动关闭或出现新回答，复制后按钮会变为“已复制”。
- **无障碍元素定位**：优先通过 macOS 无障碍树读取当前应用的可点击控件、输入框与按钮，以 `press #N`、`type #N "文字"`、`focus #N` 精确操作；执行前实时校验元素，失效时自动提示重新定位。视觉模型坐标同样支持。
- **屏幕标注与字幕**：内置 Metal 渲染的透明叠加层，可在屏幕上自由圈选、画箭头、写文字、播放实时字幕，也可以真正操作画板/绘图软件里的画笔。
- **任务历史与跨应用记忆**：自动归档每一步操作与截图，支持在「任务历史」中查看与再次运行，也能按时间段回溯之前看过的网页、文件、聊天与终端内容。
- **原生安全与隐私**：配置保存于本机 `UserDefaults`，API 密钥保存在 **macOS 钥匙串**（`ai.miniskydive.app.credentials`），不会写入代码仓库；屏幕与语音数据只发送给你自己配置的模型服务。

## 系统要求

- macOS 14 Sonoma 或更高版本（推荐 Apple Silicon）
- 任意支持图像输入的 OpenAI 兼容视觉大模型接口
- 首次使用需要授予：屏幕录制、辅助功能、麦克风、语音识别权限

## 安装

### 方式一 · 下载 macOS 安装包

前往 [GitHub Releases](https://github.com/coding-alt/MiniSkydive/releases/latest) 下载 [**`MiniSkydive-macOS-arm64.dmg`**](https://github.com/coding-alt/MiniSkydive/releases/latest/download/MiniSkydive-macOS-arm64.dmg)，将 `MiniSkydive.app` 拖入 **应用程序（Applications）** 即可。

首次打开如被系统拦截，请右键点击 App 选择 **打开**。首次启动若提示访问钥匙串，请点击 **始终允许** 并输入一次登录密码（用于读取保存在本机的模型密钥）。

### 方式二 · 从源码构建运行

**环境要求：** macOS 14+、Xcode Command Line Tools（`xcode-select --install`）、Swift 5.9+。

```bash
git clone https://github.com/coding-alt/MiniSkydive.git
cd MiniSkydive

# 1. 一键构建原生 macOS 应用
./install.sh

# 2. 启动 MiniSkydive
./start_app.sh
```

首次启动后，在屏幕底部悬浮栏点击钥匙图标（或进入「设置 → 模型设置」）填写接口地址、模型名称与密钥并保存即可。

## 模型配置

提供任意兼容 OpenAI 格式的视觉大模型服务，直接在应用内配置：

| 配置项 | 说明 |
| :--- | :--- |
| 视觉模型 | 首次使用请通过悬浮栏钥匙图标或 **设置 → 模型设置** 自行填写接口地址、模型名称与 API 密钥，点击 **保存** 立即生效，无需重启。应用不内置任何服务地址、模型名称或密钥，支持火山方舟（Volcengine Ark）以及任意兼容 `/v1/chat/completions` 且支持图像输入的模型服务。 |
| 语音识别 | 默认使用「系统自带」的 Apple 语音识别，在应用内本机完成中文流式转写，无需下载模型、无需密钥。也可切换为「在线识别服务」：内置硅基流动 SiliconFlow、智谱 BigModel、阿里云百炼、阶跃星辰 StepFun、MiniMax 等国内厂商预设，选择后自动填入接口地址和推荐模型；填写 API 密钥（或自定义接口地址与密钥）后，应用会自动请求该服务的模型列表并加载可选模型。 |

> **模型要求：** 视觉模型必须支持图像输入（`image_url`）。应用会根据你填写的接口自动适配：火山方舟接口会关闭快动作深度思考并采用 0–1000 归一化坐标；其他 OpenAI 兼容服务使用像素坐标。未填写接口地址或模型名称时，应用不会发送任何模型请求，并会提示先去「设置 → 模型设置」完成配置。

## 权限说明

在应用内打开 **设置 → 权限**，按页面提示逐项开启；开启后回到应用点击「刷新授权状态」即可：

| 权限 | 用途 |
| :--- | :--- |
| 屏幕录制 | 看到当前屏幕，才能看懂界面并帮你操作。 |
| 辅助功能 | 帮你点击、输入、滚动页面和绘制。 |
| 麦克风 | 听你说话，接收语音指令。 |
| 语音识别 | 把你说的话转成文字。 |

> **没有麦克风也能用**：例如未接耳机的 Mac mini，启动时会提示「未检测到麦克风，语音输入暂不可用；你仍然可以直接输入文字」，不会卡死；文字输入、桌面操作与屏幕标注均可正常使用。后续接入耳机或麦克风后会自动恢复语音功能。

## 快捷键与悬浮栏

| 快捷键 | 功能 |
| :--- | :--- |
| `⌃Space` | 开始 / 暂停语音监听 |
| `⌥Space` | 显示 / 隐藏悬浮栏 |
| `⌥D` | 开启 / 退出屏幕绘画模式 |
| `Esc` | 清除屏幕标注并退出绘画模式，或中止当前任务 |
| `Esc × 2` | 暂停监听并停止当前任务（按 `⌃Space` 可恢复） |

悬浮栏集成了状态提示、文字输入、模型快捷设置、任务历史与设置入口；点击画笔图标（或按 `⌥D`）可开启屏幕绘画工具栏，切换画笔/荧光笔、颜色与清除墨迹。

可以试试这些指令：

- 「打开浏览器玩扫雷」
- 「搜索重要新闻并总结」
- 「打开浏览器搜索今天北京的天气」
- 「用计算器算 1234 乘以 5678」
- 「在屏幕上画一个笑脸」或「圈出屏幕上的这个按钮」

### 常用脚本

| 命令 | 作用 |
| :--- | :--- |
| `./start_app.sh` | 启动应用（尚未构建时会自动构建） |
| `./start_app.sh build` | 重新构建原生应用 |
| `./start_app.sh stop` | 停止 MiniSkydive |
| `./start_app.sh doctor` | 检查签名、包结构与运行状态 |
| `./app/scripts/bundle.sh` | 构建并签名 `MiniSkydive.app` |
| `./app/scripts/package_dmg.sh` | 打包发布用 `.dmg` 并输出 SHA-256 |
| `./app/scripts/setup_dev_cert.sh` | 创建本机固定签名证书（只需运行一次） |

## 技术架构

| 模块 | 原生实现 |
| :--- | :--- |
| 界面 | SwiftUI（Material Design 3 风格，全中文） |
| 屏幕捕获与变化检测 | ScreenCaptureKit + 原生帧差估计 |
| 麦克风采集 | AVAudioEngine（24 kHz 单声道 PCM） |
| 默认语音识别 | Apple Speech Framework（`SFSpeechRecognizer`）+ 本地能量端点检测 |
| 可选在线语音识别 | OpenAI 兼容转写接口 |
| 任务规划与反思 | 进程内 `SkyDiveRuntime` + 流式模型客户端 |
| 无障碍元素定位 | Accessibility API（元素表 + 执行前实时校验） |
| 桌面操作执行 | 原生 Quartz（CGEvent）/ Accessibility |
| 屏幕墨迹与字幕 | Metal 渲染 + 原生 Overlay |
| 历史与记忆 | 本地 `HistoryStore` + 共享滑动窗口记忆 |
| 配置持久化 | UserDefaults + macOS 钥匙串 |

## 项目结构

```text
app/
├── Sources/MiniSkydiveApp/    # SwiftUI 应用、设置、悬浮栏与窗口
├── Sources/MiniSkydiveKit/    # 智能体内核、语音、屏幕捕获、动作执行与 Overlay
├── Resources/                 # Info.plist、图标与资源
├── Package.swift              # Swift Package 定义
└── scripts/                   # 构建、打包与签名脚本
install.sh / start_app.sh      # 一键构建与启动脚本
assets/                        # 仓库素材
```

## 开发与签名说明

- **本机反复重新打包**：先运行一次 `./app/scripts/setup_dev_cert.sh` 创建固定的 `Skydive-Agent Dev` 签名证书。之后 `bundle.sh` 会自动复用它，macOS 会把每次重新构建都视为同一个应用，不会反复申请权限。
- **对外分发**：请使用你自己的 `Developer ID Application` 证书签名并公证 `.dmg`。

## 致谢

本项目的起点来自 [MiG-NJU/MiniSkydive](https://github.com/MiG-NJU/MiniSkydive) 开源项目，衷心感谢原作者与贡献者的早期实现和探索；也感谢 OpenAI SkyDive 在产品交互与桌面智能体方向上带来的启发，以及开源社区在桌面自动化与无障碍定位方面分享的实践。

## 开源协议

本项目基于 [Apache-2.0 License](LICENSE) 开源。
