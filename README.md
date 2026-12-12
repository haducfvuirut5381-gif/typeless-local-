# Typeless Local — macOS 本地离线中英语音输入工具

专为 Apple Silicon（M1/M2/M3/M4）打造的 **100% 本地离线** 类 Typeless 语音听写工具，专注 **中文、英文及中英混说**。

## 核心特性

- **原生 macOS 菜单栏常驻 App + 悬浮胶囊 HUD**：按住快捷键说话时，屏幕底部弹出非抢焦点（non-activating）的动态声波悬浮胶囊，松开后自动识别并直接上屏到任意输入框（微信、VS Code、浏览器、备忘录、终端等）。
- **Apple Silicon MLX GPU 原生加速**：
  - **语音识别 (ASR)**：基于 `qwen3-asr-mlx`（默认 `Qwen3-ASR-1.7B-4bit`，可选 `0.6B-4bit` / `1.7B-8bit`），中英混说与标点准确率极高。
  - **本地 AI 智能润色**：基于 `mlx-lm`（默认 `Qwen2.5-1.5B-Instruct-4bit`，可选 `3B-4bit`），自动去除“嗯/呃/那个/um/uh”口癖、识别口误自我纠正（如“明天三点，不对四点”→“明天四点”）、补全规范标点，且严格保留原始语言（不翻译、不把你的话当成问题去回答）。支持一键关闭切回纯逐字转写。
- **个人专有词库（热词）**：添加常用英文术语、人名、产品名，同时注入 ASR 上下文和润色模型。
- **隐私零上传**：除首次启动自动下载离线模型外，所有音频与文字均在本机 `127.0.0.1` 闭环处理。

## 目录结构

```
typeless-local/
├── engine/                 # 本地 Python MLX 推理服务（Qwen3-ASR + Qwen2.5-Instruct）
│   ├── pyproject.toml
│   └── server.py
├── macos/                  # 原生 SwiftUI + AppKit macOS 应用源码
│   ├── Package.swift
│   └── Sources/TypelessLocal/
├── scripts/
│   └── build_app.sh        # 一键编译并打包 dist/TypelessLocal.app
└── dist/
    └── TypelessLocal.app   # 本地构建生成的应用包，未纳入仓库
```

> 注：`dist/` 和 `.venv/`、`.build/` 等构建产物均未提交到仓库。需要应用包时，请按下方“重新构建”生成本地产物，或从 GitHub Releases 下载（如有）。

## 快速使用

1. **启动应用**：先按“重新构建”生成本地 `dist/TypelessLocal.app`，再双击打开（或运行 `open dist/TypelessLocal.app`）。该应用包不在仓库中。
2. **授予系统权限**（首次打开设置窗口时会引导）：
   - **麦克风**：采集本地语音。
   - **隐私与安全性 → 辅助功能（Accessibility）**：用于转写完成后自动将文字输入到当前光标处（注意：不是左侧的“语音控制”）。
3. **离线模型已预缓存**：默认离线模型（`Qwen3-ASR-1.7B-4bit` 与 `Qwen2.5-1.5B-Instruct-4bit`）缓存于 `~/.cache/typeless-local/models`，首次切换其他模型时默认通过国内 ModelScope（魔搭）高速镜像自动下载，下载完成后全程 100% 离线运行。
4. **开始听写**：在任意输入框中，**轻按一下 `Option + S (⌥ + S)`** 开始录音、说完再按一下结束；或**长按 `Option + S`** 说话、松开即自动上屏（录音中按 `Esc` 可取消）。可在设置中切换 `⌥ + D`、`⌃⇧ + Space` 或单键 `右 ⌥` / `Fn`。

## 重新构建

```bash
./scripts/build_app.sh
```
