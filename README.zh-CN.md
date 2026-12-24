<div align="center">

# GeminiFolders

**为 macOS 官方原生 `Gemini.app` 打造的开源会话文件夹伴侣**

[English](README.md) · [简体中文](README.zh-CN.md) · [底层架构说明](docs/ARCHITECTURE.md)

[![Platform](https://img.shields.io/badge/Platform-macOS%2015%2B%20(Apple%20Silicon)-111827?style=flat-square&logo=apple&logoColor=white)](https://github.com/codebyelvis/gemini-macos-folders)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![Dependencies](https://img.shields.io/badge/Dependencies-Zero-0ea5e9?style=flat-square)](Package.swift)
[![Privacy](https://img.shields.io/badge/Privacy-100%25%20%E6%9C%AC%E5%9C%B0%20%7C%200%20%E8%81%94%E7%BD%91-10b981?style=flat-square)](#隐私与安全边界)
[![License](https://img.shields.io/badge/License-MIT-6366f1?style=flat-square)](LICENSE)

</div>

---

Google 发布的 macOS 官方 `Gemini.app`（`com.google.GeminiMacOS`）是纯原生 **Swift + AppKit + SwiftUI + Metal + gRPC** 客户端，并非 Electron 或浏览器套壳，所以 Chrome 上熟悉的文件夹插件（`Voyager`、`Ophel`、油猴脚本）在桌面端全部失效。**GeminiFolders** 是一个纯 Swift 6 零第三方依赖的独立原生伴侣应用，基于 macOS 辅助功能（`AXUIElement`）与原生 Deep Link 双通道，在不注入代码、不破坏官方签名、不关闭 SIP、不读一句聊天正文的前提下，把多级目录、标题前缀自动预选与 **`⌃⌥F → ↵`** 两键归档带回 `Gemini.app`。

<p align="center">
  <img src="docs/assets/hud-preview.svg" alt="GeminiFolders macOS Sequoia 悬浮 HUD 预览" width="880" />
</p>

## 核心功能

- **两键秒归档（`⌃⌥F → ↵`）**：在 `Gemini.app` 前台按下 `⌃⌥F`，悬浮 HUD 捕获当前激活会话，按文件夹的 `match_prefix` 关键词自动预选目标目录（未命中则沿用上次目录），直接敲回车即可归档并把焦点还给 Gemini。
- **多级目录与事务保护**：支持任意层级嵌套目录。移动目录时在 `BEGIN IMMEDIATE` 事务内递归校验祖先链，杜绝环路；删除目录时原子性把子目录与会话提升到上级目录，绝不级联误删本地记录，更不会动到 Gemini 远端会话。
- **新老会话双通道直达**：仍在侧栏可见区的会话通过 `AXPress` 原位秒切；滚出虚拟列表的历史老会话或原生侧栏收起时，自动走 `googlegemini://conversation/<id>` 在现有主窗口原位打开，不开多余新窗。
- **前台作用域快捷键与 Mini Chat 防误归**：默认 `⌃⌥F` 仅在 `Gemini.app` 处于前台时通过 Carbon `RegisterEventHotKey` 挂载（避开 macOS 文本框原生 `⌥F` 右跳词冲突）；当 `Option+Space` Mini Chat 或设置窗获得焦点时，自动暂停“归档当前会话”防止误归后台主窗旧对话，同时保留目录检索与打开能力。
- **多账号工作区与 JSON 备份**：内置本地 Profile 隔离（如 `Default`、`Work`、`Personal`），支持一键导出和导入 JSON 归类树，方便换机迁移。

---

## 快速上手

### 方式一：下载预编译版本（推荐）

1. 前往 [GitHub Releases](https://github.com/codebyelvis/gemini-macos-folders/releases) 下载 `GeminiFolders-v0.1.0-macos-arm64.zip`。
2. 解压并将 `GeminiFolders.app` 拖入 `/Applications`。
3. 本开源构建采用本机 ad-hoc 签名而非 Apple 公证签名，首次运行前执行一行命令清除隔离属性：
   ```bash
   xattr -cr /Applications/GeminiFolders.app
   ```
4. 启动 `GeminiFolders.app`，应用会安静常驻在顶部菜单栏（Menu Bar）。
5. 按引导开启**辅助功能**权限：`系统设置 → 隐私与安全性 → 辅助功能 → 勾选 GeminiFolders`。
6. 切回 `Gemini.app`，按下 **`⌃⌥F`** 即可开始归类。

### 方式二：10 秒源码编译（无需安装完整 Xcode）

仅需 **macOS 15+** 与 **Xcode Command Line Tools**（Swift 6.0+），零第三方依赖：

```bash
git clone https://github.com/codebyelvis/gemini-macos-folders.git
cd gemini-macos-folders

# 运行单元测试（SQLite 事务不变量、前缀匹配、多屏几何）
make test

# 编译 Release 并安装到 /Applications/GeminiFolders.app
make install
```

如果只想先在本地目录打包试用，执行 `make app` 会直接生成 `dist/GeminiFolders.app`。

---

## 底层实现原理

桌面端伴侣最容易踩的坑是硬编码像素坐标或强改宿主二进制。`GeminiFolders` 的每一条交互路径都先在真机上对 `com.google.GeminiMacOS` 做了实测验证，再落进代码：

<p align="center">
  <img src="docs/assets/architecture-flow.svg" alt="GeminiFolders 双通道架构图" width="900" />
</p>

1. **主窗口定位与侧栏子树隔离**：
   - `Gemini.app` 失焦或切换空间时 `AXWindows` 可能为空或混入设置窗、Mini Chat，因此优先读 `AXMainWindow` 并核验结构标识 `sidebar_toggle`（即使侧栏收起，该按钮依然存在）。
   - 节点遍历严格限定在 `AXSplitGroup → 侧栏 AXGroup → AXScrollArea → AXOutline` 内，**绝不进入右侧聊天正文区域**。
2. **三个实机踩出来的 AX 细节**：
   - **标题在 `AXDescription` 而非 `AXTitle`**：侧栏会话按钮暴露 `AXIdentifier = "sidebar.conversation.c_<16hex>"`，不含 `AXTitle`，完整纯标题位于 `AXDescription`。
   - **`AXOutline.AXSelectedRows` 恒为空**：必须逐个检查会话按钮自身的 `AXSelected == true`，且仅在唯一命中（`count == 1`）时认定为当前激活会话。
   - **SwiftUI 侧栏按钮的 `AXPress` 会返回 `-25200`**：实测 `AXUIElementPerformAction(..., kAXPressAction)` 虽然返回 `AXError.failure`（`-25200`），但实际上已经原位切换成功。`ConversationOpener` 会在短时等待后复核 `AXSelected` 是否迁至目标 ID，避免误触发回退。
3. **双 ID 差异与按需点查兜底**：
   - Gemini 本地缓存库 `ChatInfo2.store` 的 `ZCHATINFOSTOREDMODEL` 表同时存了 `ZCHATUUID`（与侧栏 `AXIdentifier` 100% 一致）和 `ZROBINCONVERSATIONID`（约 15% 的会话两者不同，少量为空）。
   - 归档时，`RobinIDResolver` 以只读不可变模式（`SQLITE_OPEN_READONLY | SQLITE_OPEN_URI` + `?immutable=1`）按 `ZCHATUUID` 单条点查 `ZROBINCONVERSATIONID` 并一并落库，既不锁住 Gemini 的 WAL，也不碰加密列 `ZENCRYPTEDPROTOBYTES`。
   - 回访历史老会话或收起侧栏状态下，优先通过 `googlegemini://conversation/<chat_id>` 原位切入；若两条 ID 不同且首次无响应，再用 `<robin_id>` 兜底一次。

更多细节见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

---

## 隐私与安全边界

| 检查项 | GeminiFolders 承诺 |
| --- | --- |
| **所需系统权限** | 仅需 **辅助功能（Accessibility）** |
| **网络流量** | **`0 KB`**（完全离线，无埋点、无遥测、无自动联网） |
| **输入监控权限** | **不需要**（快捷键走 Carbon `RegisterEventHotKey`，仅在 Gemini 前台挂载） |
| **完全磁盘访问权限** | **不需要** |
| **聊天正文内容** | **从不读取**（AX 遍历仅限左侧目录树，跳过正文区） |
| **加密缓存 / 钥匙串 / Cookie** | **从不触碰**（不解析 `ZENCRYPTEDPROTOBYTES`，不读 OAuth Token 与 Keychain） |
| **官方 `Gemini.app` 二进制与签名** | **零修改**（保留 Google 原生代码签名、Hardened Runtime 与自动更新） |
| **本地数据落盘位置** | `~/Library/Application Support/GeminiFolders/folders.sqlite`（标准 SQLite + JSON 导出） |

---

## 快捷键与效率工作流

### 快捷键速查

| 快捷键 | 说明 |
| --- | --- |
| `⌃⌥F` | 在 `Gemini.app` 前台呼出或收起悬浮 HUD（可在设置中修改） |
| `Enter`（`↵`） | 焦点在顶部卡片时一键归档当前会话；焦点在列表时展开目录或打开选中会话 |
| `⌥ + Enter` | 将当前会话直接归入当前高亮的文件夹 |
| `↑` / `↓` | 在顶部归档卡片、文件夹与会话条目之间移动 |
| `←` / `→` | 折叠或展开当前高亮的文件夹 |
| `⌘N` | 新建文件夹（设置 Emoji 图标、父级目录与 `match_prefix` 规则） |
| `⌘R` | 编辑高亮文件夹或修改会话的本地显示标题 |
| `Esc` | 依次清空搜索词、退出行内编辑或收起 HUD 并归还焦点给 `Gemini.app` |

> **为什么默认用 `⌃⌥F` 而不是 `⌥F`？** 在 macOS 上，`⌥F` 是 Cocoa 文本框原生的向右跳词快捷键（`moveWordForward:`），在 Gemini 输入英文提示词时会直接冲突。默认 `⌃⌥F` 避开了这个问题；如果你在设置里手动录制了裸 `⌥F`，界面也会给出冲突提示。

### 标题前缀自动路由（`match_prefix`）

给任意文件夹配置英文或中文逗号分隔的关键词（忽略大小写，并自动忽略标题开头的 `[]`、`【】`、`#` 等包裹符号）：

- `⚡ 架构与设计` → `OpenSpec, RFC, ADR, Swift`
- `🔍 论文与调研` → `Paper, Bench, 调研`
- `🍵 茶器笔记` → `紫砂, 茶器, 岩茶`

以后在相关对话里按 `⌃⌥F`，顶部卡片会自动预选对应目录并标出 **`Auto ↵`**，再敲一下回车就能归档完毕。

### 多账号 Profile 与 JSON 迁移

- 可在菜单栏或 HUD 右上角胶囊随时切换 `Default`、`Work`、`Personal` 等工作区，不同 Profile 的目录和归档互不干扰。
- 在 **Settings → Local Backup & Privacy** 中可随时导出或导入 JSON 备份，跨电脑迁移目录结构无需手动重建。

---

## 常见问题（FAQ）

**删除文件夹或移除收藏，会删掉 `Gemini.app` 里的真实对话吗？**
不会。删除文件夹会把子目录和已归档会话原子提升到上一级；移除收藏也只删除本地 `folders.sqlite` 里的书签记录，绝不会操作 Gemini 账号里的远端会话。

**使用 `Option+Space` Mini Chat 小窗时会误归档吗？**
不会。`GeminiFolders` 会检查当前焦点窗口是否为主聊天窗；处于 Mini Chat 或设置窗焦点时，会自动暂停归档当前会话，但依然可以检索并点击打开已归档的历史对话。

**如果我把 Gemini 原生侧栏收起来了怎么办？**
收起侧栏后原生 `AXOutline` 会暂时隐藏，HUD 会提示并给出一个「展开侧栏（Expand）」按钮；即使不展开侧栏，点击目录里保存的任意会话依然可以通过 Deep Link 直接原位打开。

**官方 `Gemini.app` 升级后会影响使用吗？**
因为不改官方安装包，更新过程完全不受影响。就算未来 Google 调整了侧栏的 `AXIdentifier` 命名规则，你的目录树和历史记录仍安全保存在本地 SQLite 中，且 Deep Link 打开能力不受侧栏结构变化影响。

**为什么 v0.1 做成悬浮 HUD 而不是贴边常驻侧栏？**
多显示器环境下，主窗口常贴紧副屏左边缘，外部贴边窗口没有可靠附着空间，且在全屏 Space 和台前调度（Stage Manager）切换时容易抖动误跟。按需呼出的居中 HUD 会自动落到 `Gemini.app` 所在的屏幕可见区，平时零遮挡。

---

## 开源协议

[MIT](LICENSE) © 2026 elvis (`codebyelvis`)
