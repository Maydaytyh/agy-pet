# 🐾 AgyPet

**非官方、轻量级原生 macOS 桌面小宠物，专为 [Google Antigravity](https://antigravity.google) 打造。**

[English README](./README.md)

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-blue?logo=apple)](https://github.com/Maydaytyh/agy-pet/releases)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen)](#技术架构)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](./LICENSE)

<p align="center">
  <img src="./assets/agypet-promo.gif" alt="AgyPet 演示" width="800" />
</p>

> **免责声明**：AgyPet 是社区自研的非官方工具，与 Google 无隶属或背书关系。项目基于 Antigravity 的 Hooks 机制，并读取其 macOS 辅助功能（Accessibility）侧边栏树（及可选本地接口），若未来 Antigravity 客户端 UI 结构变化可能需要同步适配。

在 macOS 上同时跑多个 Antigravity 并行对话时，点击系统右上角的原生通知往往只会把窗口提到前台，而不会切到刚刚完成的那条具体对话。

**AgyPet** 用一个零第三方依赖的原生悬浮小猫解决这个问题：实时在小猫下方展示运行中和已完成的会话胶囊，**一键直接切回对应 `conversationId` 会话**。

---

## ✨ 核心特性

- **小猫下方实时会话胶囊**：
  - **运行中**：Agent 开始工作时，小猫下方自动出现毛玻璃胶囊，左侧带青色旋转加载圈和会话标题（支持多条并行对话纵向堆叠）。
  - **完成 / 出错**：任务结束时胶囊保留在下方，图标切换为**绿色对勾 `✓`**（出错为红色 `!`），小猫欢呼并亮起未读角标与轻柔提示音。
  - **点击即进入 & 消失**：点击带 `✓` 的胶囊（或小猫）立刻跳转至该会话，并自动消掉该胶囊。
- **按精确 ID 零弹窗直点侧边栏（主路径）**：
  - 借助 macOS 辅助功能（`AXUIElement`）直接定位 Antigravity 侧边栏中精确对应 `/c/<conversationId>` 的 `AXLink` 并原生触发点击——**不弹 `Cmd + K` 搜索框、不碰剪贴板、同名会话也不会跳错**。
  - 自动从侧边栏同步 Antigravity 的真实对话标题显示在胶囊上。
  - **安全 `Cmd + K` 兜底**：仅当侧边栏被收起或会话被折叠隐藏时，才回退到强校验的 `Cmd + K` 搜索（每次发键前校验 Antigravity 为前台并按 PID 精准投递，且完整备份/恢复所有剪贴板类型并附加 `TransientType` / `ConcealedType` 标记）。
- **原生 macOS 细节打磨**：
  - **单写者状态分离**：`pet-state.json` 仅由 Hook 写入、`pet-ui.json` 仅由 App 写入，彻底避免并发覆盖。
  - 支持多屏拖动与显示器拔插自动重定位；拖到屏幕底部时胶囊自动翻到小猫上方。
  - 自动识别中/英文系统语言；内置原生**开机自启动**（`SMAppService`）；待机自动降帧（~10fps），隐藏或被遮挡时自动暂停动画省电。

---

## 🚀 快速安装

### ⚡ 一句话让 Agent 帮你装

直接把下面这句话发给 Antigravity（或任意 macOS Coding Agent）：

```text
帮我安装 https://github.com/Maydaytyh/agy-pet ：克隆仓库并执行 `make install`，装好启动后引导我给 `~/Applications/AgyPet.app` 开启辅助功能权限。
```

### 环境要求
- macOS 14.0+（已在 Apple Silicon 实测；Intel `x86_64` 在 CI 中编译验证，暂未在物理 Intel 机型实测）
- Xcode Command Line Tools（`xcode-select --install`）—— Hook 与安装脚本依赖其中的 `/usr/bin/python3`，源码构建也需要它
- [Google Antigravity](https://antigravity.google) 桌面端

### 方式一：源码一键编译安装（推荐）

```bash
git clone https://github.com/Maydaytyh/agy-pet.git
cd agy-pet
make install
```

`make install` 会自动完成：
1. 停止旧进程，编译 `AgyPet.app`（自动渲染高清 `AppIcon.icns`）安装到 `~/Applications/AgyPet.app`；
2. 复制 `hooks/pet-hook.py` 到 `~/.gemini/config/hooks/pet-hook.py`；
3. **原子无损合并** `"agy-pet"`（`PreInvocation` + `Stop`）到 `~/.gemini/config/hooks.json`，保留你已有的其他 Hook；
4. 启动 `AgyPet.app`。

### 方式二：从 GitHub Release 预编译包安装

由于 CI 预编译产物目前采用 ad-hoc 签名（未经 Apple Developer ID 公证）：
1. 从 [Releases](https://github.com/Maydaytyh/agy-pet/releases) 下载并解压 `AgyPet-v*-macOS-universal.zip`；
2. 确认压缩包来源可靠后，移除整个解压目录的浏览器下载隔离属性：
   ```bash
   xattr -dr com.apple.quarantine ./AgyPet
   ```
3. 无需编译直接安装预编译 `.app` 与 Hook（仍需 Xcode CLT 提供的 `/usr/bin/python3`）：
   ```bash
   ./AgyPet/scripts/install.sh --from-app ./AgyPet/AgyPet.app
   ```

> **开发与免重复授权提示**：ad-hoc 签名的 App 每次重编会改变哈希导致辅助功能权限失效。若你本地修改代码，可运行一次 `make sign-setup` 在登录钥匙串中创建本地自签代码签名证书（`AgyPet Local Dev`），之后重编永久保留辅助功能权限（该操作会在登录钥匙串中加入一张受信任的本地代码签名证书，随时可用 `make sign-remove` 彻底删除）。

### 一次性开启辅助功能权限

1. 右键点击桌宠（或点顶部菜单栏 `🐾`），选择 **`⚠️ 开启一键直达（去授权辅助功能…）`**；
2. 将 `AgyPet.app` 拖入 **系统设置 → 隐私与安全性 → 辅助功能** 并打开开关；
3. 如开启后仍提示缺少权限，重启一次即可：`pkill -x AgyPet && open ~/Applications/AgyPet.app`。

---

## 🛠 技术架构

```text
Antigravity 桌面端
  │  PreInvocation / Stop Hooks (~/.gemini/config/hooks.json)
  ▼
~/.gemini/config/hooks/pet-hook.py  (Python 3 标准库，原子 fsync+replace，0600 权限)
  │  单写者写入 -> ~/.gemini/config/hooks/pet-state.json
  ▼
AgyPet.app  (原生 Swift / AppKit，kqueue 监听，只读 pet-state.json)
  │  UI 状态（已关闭记录/侧边栏标题）-> ~/.gemini/config/hooks/pet-ui.json (0600)
  │  点击时定位侧边栏中精确对应 /c/<conversationId> 的 AXLink
  ▼
AXUIElementPerformAction(link, kAXPressAction)  ──▶  零弹窗瞬切目标会话！
```

### 仓库结构

```text
agy-pet/
├── Sources/
│   ├── Models.swift          # 强类型状态枚举、容错解码与中英本地化
│   ├── Jumper.swift          # 精确 ID 侧边栏 AXPress + 强校验 Cmd+K 兜底
│   ├── PetView.swift         # 矢量太空小猫（隐藏/遮挡自动停帧省电）
│   ├── SessionPillView.swift # 毛玻璃会话胶囊（加载圈 / ✓ / !）
│   ├── AppDelegate.swift     # 悬浮面板、kqueue 监听、动态菜单与开机自启
│   └── main.swift            # 程序入口（支持 --unregister-login-item）
├── hooks/
│   └── pet-hook.py           # Antigravity PreInvocation / Stop Hook 桥接
├── scripts/
│   ├── build.sh              # 支持 arm64 / x86_64 / universal 打包与生成图标
│   ├── generate-icon.swift   # CoreGraphics 渲染 AppIcon.iconset
│   ├── install.sh            # 安全安装脚本（支持源码构建或 --from-app）
│   ├── uninstall.sh          # 彻底卸载（自动注销登录项、保留其他 Hook）
│   ├── setup-signing.sh      # 可选：创建本地自签开发证书
│   └── remove-signing.sh     # 移除本地自签开发证书
├── tests/
│   └── test_pet_hook.py      # 完整单元测试（生命周期、并发、锁超时、容错、子会话跳过）
└── Makefile
```

---

## 🔒 隐私与本地数据说明

- **完全离线本地运行**：不向任何外部服务器发送数据（仅在你主动配置 `remoteInstanceId` 时，点击会在浏览器打开官方 `https://antigravity.google.com/...` 链接）。
- **读取范围**：仅读取 Antigravity Hook 传入的会话元信息、`transcriptPath` 首条用户提问（用于无标题时兜底显示）以及 Antigravity 侧边栏的 `AXLink` 标题与 `/c/<id>` 链接（注：启用 AX 查询会对当前 Antigravity 进程开启一次 Chromium 的 `AXManualAccessibility`）。
- **写入范围**（本地文件均设为 `0600` 仅当前用户可读）：
  - `~/.gemini/config/hooks/pet-state.json`（仅 Hook 写）
  - `~/.gemini/config/hooks/pet-ui.json`（仅 App 写）
  - 桌宠位置、静音和显隐开关保存在标准 macOS `UserDefaults` 中。

---

## ⚙️ 可选配置与常用命令

如需点击胶囊改为打开 [Antigravity Remote Control](https://antigravity.google/docs/remote-control) 网页端对应会话，可新建 `~/.gemini/config/hooks/notify-config.json`：

```json
{
  "remoteInstanceId": "<your-instance-id>"
}
```

```bash
make test         # 语法检查 + Hook 单元测试
make build        # 构建当前架构的 dist/AgyPet.app
make universal    # 构建通用架构（arm64 + x86_64）发布包
make sign-setup   # 创建本地代码签名证书（重编不掉辅助功能权限）
make sign-remove  # 移除本地代码签名证书
make uninstall    # 注销登录项、停止桌宠并干净移除应用与 Hook 条目
```

---

## 🔧 排查指南

- **小猫下方不出现胶囊**：检查 `~/.gemini/config/hooks.json` 中是否存在 `"agy-pet"`，并在 Antigravity 发一条消息后查看 `cat ~/.gemini/config/hooks/pet-state.json`。
- **点击胶囊提示需要辅助功能权限**：确认 **系统设置 → 隐私与安全性 → 辅助功能** 中已勾选 `AgyPet.app`；若刚覆盖升级过 ad-hoc 构建，删掉旧条目重新拖入并重启。
- **点击没有切到会话**：保持 Antigravity 左侧边栏展开可走零弹窗精确直达；侧边栏收起时走 `Cmd + K` 兜底（需已授权辅助功能、QWERTY 键位布局且 Antigravity 处于前台）。

---

## 📄 开源协议

[MIT](./LICENSE)
