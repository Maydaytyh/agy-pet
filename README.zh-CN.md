# 🐾 AgyPet

**轻量级原生 macOS 桌面小宠物，专为 [Google Antigravity](https://antigravity.google) 打造。**

[English README](./README.md)

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-blue?logo=apple)](https://github.com/Maydaytyh/agy-pet/releases)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen)](#技术架构)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](./LICENSE)

在 macOS 上同时跑多个 Antigravity 并行对话时，点击系统右上角的原生通知往往只会把窗口提到前台，而不会切到刚刚完成的那条具体对话。

**AgyPet** 用一个不到 **300 KB、零第三方依赖**的原生悬浮小猫解决这个问题：实时在小猫下方展示运行中和已完成的会话胶囊，**点击即零闪烁瞬切到精确的 `conversationId` 会话**。

---

## ✨ 核心特性

- **小猫下方实时会话胶囊**：
  - **运行中**：Agent 开始工作时，小猫下方自动出现毛玻璃胶囊，左侧带青色旋转加载圈和会话标题（支持多条并行对话堆叠）。
  - **完成 / 出错**：任务结束时胶囊保留在下方，图标切换为**绿色对勾 `✓`**（出错为红色 `!`），小猫欢呼并亮起未读角标与轻柔提示音。
  - **点击即进入 & 消失**：点击带 `✓` 的胶囊（或小猫）立刻跳转至该会话，并自动消掉该胶囊。
- **零搜索框闪烁、按精确 ID 直达**：
  - 借助 macOS 辅助功能（`AXUIElement`）直接定位 Antigravity 侧边栏中精确对应 `/c/<conversationId>` 的 `AXLink` 并原生触发点击——**完全不弹 `Cmd + K` 搜索框、不碰剪贴板、同名会话也绝不跳错**。
  - 自动从侧边栏同步 Antigravity 的真实对话标题显示在胶囊上。
  - 仅在侧边栏收起或会话被折叠隐藏时，自动优雅回退到极速 `Cmd + K` 定位。
- **原生 macOS 细节打磨**：
  - 支持单屏 / 多屏自由拖动并记住坐标；拖到屏幕底部时胶囊自动翻到小猫上方防遮挡。
  - 按系统语言自动切换中 / 英文菜单。
  - 原生支持**开机自启动**（`SMAppService`）、静音开关、隐藏到菜单栏、右键快速跳转最近 8 条会话。
  - 零外部依赖：纯 Swift（`Cocoa` + `ApplicationServices` + `ServiceManagement`）+ Python 3 标准库。

---

## 🚀 快速安装

### 环境要求
- macOS 14.0+（Apple Silicon 或 Intel）
- Xcode Command Line Tools（`xcode-select --install`）
- [Google Antigravity](https://antigravity.google) 桌面端

### 一条命令安装并启动

```bash
git clone https://github.com/Maydaytyh/agy-pet.git
cd agy-pet
make install
```

`make install` 会自动完成：
1. 编译 `AgyPet.app`（并自动生成高清 `AppIcon.icns`）安装到 `~/Applications/AgyPet.app`；
2. 复制 `hooks/pet-hook.py` 到 `~/.gemini/config/hooks/pet-hook.py`；
3. **无损合并** `"agy-pet"`（`PreInvocation` + `Stop`）到 `~/.gemini/config/hooks.json`，绝不覆盖你已有的其他 Hook；
4. 启动 `AgyPet.app`。

### 一次性开启辅助功能权限（解锁零弹窗一键直达）

1. 右键点击桌宠（或点顶部菜单栏 `🐾`），选择 **`⚠️ 开启一键直达（去授权辅助功能…）`**；
2. 将 `AgyPet.app` 拖入 **系统设置 → 隐私与安全性 → 辅助功能** 并打开开关；
3. 重启一次生效：`pkill -x AgyPet && open ~/Applications/AgyPet.app`。

> **二次开发小贴士**：运行一次 `make sign-setup` 创建本地自签代码签名证书（`AgyPet Local Dev`），之后无论怎么修改源码重新 `make install`，macOS 辅助功能权限都会永久保留，无需反复重新授权！

---

## 🛠 技术架构

```text
Antigravity 桌面端
  │  PreInvocation / Stop Hooks (~/.gemini/config/hooks.json)
  ▼
~/.gemini/config/hooks/pet-hook.py  (Python 3 标准库，<5ms，原子写状态)
  │  写入 ~/.gemini/config/hooks/pet-state.json
  ▼
AgyPet.app  (原生 Swift / AppKit，内核 kqueue 监听，待机零轮询)
  │  点击时定位侧边栏中对应 /c/<conversationId> 的 AXLink
  ▼
AXUIElementPerformAction(link, kAXPressAction)  ──▶  零弹窗瞬切目标会话！
```

---

## 🧰 常用命令

```bash
make test         # 运行 Hook 单元测试
make build        # 构建当前架构的 dist/AgyPet.app
make universal    # 构建通用架构（arm64 + x86_64）发布包
make sign-setup   # 创建本地代码签名证书（重编不掉辅助功能权限）
make uninstall    # 干净卸载（仅移除 agy-pet 条目，保留其他 Hook）
```

---

## 📄 开源协议

[MIT](./LICENSE)
