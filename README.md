<p align="center">
  <strong>简体中文</strong> · <a href="./README_EN.md">English</a>
</p>

<p align="center">
  <img src="./Resources/PsstV2Assets/Assets.xcassets/AppIcon.appiconset/AppIcon-128@2x.png" width="96" height="96" alt="Psst! 应用图标">
</p>

<h1 align="center">Psst!</h1>

<p align="center">
  把 Mac 菜单栏里不常用的图标收进轻量毛玻璃收纳框，需要时点一下即可展开。
</p>

<p align="center">
  <a href="https://github.com/zalelew/psst/releases/latest/download/Psst.zip"><strong>下载 Mac 版（Psst.zip）</strong></a> ·
  <a href="https://github.com/zalelew/psst/releases/latest">最新版本说明</a> ·
  <a href="#本地构建与二次开发">从源码构建</a> ·
  <a href="./LICENSE">MIT 协议</a>
</p>

<p align="center">
  <sub>支持 macOS 13+（macOS 27+ 启用原生容器隐藏引擎） · Apple Silicon (<code>arm64</code>) · ad-hoc 签名（未公证） · 纯本地运行</sub>
</p>

---

## 效果演示

<p align="center">
  <img src="./docs/assets/hero-showcase-cn.png" width="880" alt="Psst! 菜单栏三步效果对比：收纳前拥挤的菜单栏、收纳 6 个图标后只留猫爪的清爽菜单栏，以及点击展开紧贴菜单栏下方的自适应毛玻璃独立收纳框">
</p>

1. **收纳前**：各类常驻工具占满顶部右侧菜单栏，容易与刘海区冲突。
2. **拖入收纳后**：只有你主动收纳的图标隐匿进固定宽度的猫爪图标后，其余系统项与常驻工具原样保留。
3. **一点展开收纳框**：左键点击 Psst! 图标，紧贴菜单栏正下方展开自适应毛玻璃独立收纳框；左/右键照常唤出原软件菜单与弹窗，按住 `⌘` 可调整顺序或拖回常驻栏，移开鼠标后自动收起。

---

## 为什么选择 Psst!

- **容器式收纳，不破坏原软件原生体验**
  点击展开独立毛玻璃收纳框，左/右键交互还原各软件原本的菜单与自定义弹窗，**绝不强行篡改或搬移微信等第三方应用的主窗口位置**。内置五重防误折叠守卫，操作下拉菜单、二级菜单或弹窗时不会提前收起。
- **零权限即可起用，授权方式按需二选一**
  安装打开后无需授予任何隐私权限，右键 **「快速收纳应用（免授权）」** 或点击空收纳框 **`+`** 即可勾选隐藏、恢复与排序。需要开启按住 `⌘` 直接拖入与收纳框原位点击时，在 macOS 27.3+ 可自由选择 **仅添加菜单栏上需要使用的软件**，或开启 **完全访问权限**，系统设置正下方提供清晰悬浮指引。
- **只藏你收进去的图标，异常退出毫秒级复原**
  自动采集全机运行进程（含后台 Helper 与系统附加宿主）构建白名单，防止未收纳工具被误藏，并在限制生效期间自动保活系统 **快速用户切换** 菜单。macOS 27+ 隐藏限制与进程 XPC 生命周期绑定，即使进程被 `kill -9` 强杀，系统也会立即恢复全部图标。

### 当前能力边界与已知限制

- **仅支持手动收纳**：支持 `⌘` 拖入和菜单勾选收纳，暂不支持按规则自动分组或条件隐藏。
- **架构范围**：官方预编译发布包目前为 **Apple Silicon (`arm64`)** 单架构；Intel Mac 可按下方步骤从源码本地构建。
- **签名与公证状态**：当前发布包采用 **ad-hoc 签名**，无付费 Apple Developer ID 签名，未经过苹果公证。
- **macOS 27.3 控制中心策略边界**：在 macOS 27.3 原生可见性限制激活期间，系统考核策略会同步屏蔽控制中心的「专注模式」「隔空投送」「正在播放」模块；「快速用户切换」已由 Psst! 自动原生保活。
- **macOS 13–26 兼容模式**：在 macOS 13–26 上自动回退为传统动态宽度分隔项引擎。

---

## 安装与第一次成功使用

- **最新稳定版直链**：[下载 Psst.zip](https://github.com/zalelew/psst/releases/latest/download/Psst.zip)（仅 Apple Silicon `arm64`，请勿误下 *Source code*）
- **发布说明与 SHA-256 校验值**：[查看最新版本页](https://github.com/zalelew/psst/releases/latest)

### 运行前提

| 项目 | 说明 |
|---|---|
| 系统版本 | macOS 13.0 及以上（macOS 27+ 启用原生容器隐藏引擎） |
| 芯片架构 | 预编译包为 Apple Silicon (`arm64`) |
| 签名状态 | ad-hoc 签名，**无 Developer ID 签名、未公证** |
| 联网范围 | 无统计、无遥测；仅在你检查更新时访问公开的 GitHub Releases 清单 |

### 安装步骤

1. 点击 [下载最新 `Psst.zip`](https://github.com/zalelew/psst/releases/latest/download/Psst.zip)（或前往 [最新发布页](https://github.com/zalelew/psst/releases/latest) 在 Assets 中选择 `Psst.zip`，切勿误选 *Source code*）。
2. 解压 `Psst.zip`，将 **`Psst!.app`** 拖入 **`/Applications`（应用程序）** 文件夹。
   - **必看**：在 macOS 27+ 系统中，`MenuBarAgent` 仅对位于 `/Applications` 内的应用按 Bundle ID 维护菜单栏可见性白名单。
3. 打开 **`Psst!.app`**。菜单栏会出现一只小猫爪图标（纯菜单栏常驻，不显示 Dock 图标，不弹出主窗口）。
4. **若系统提示“无法验证开发者”**：
   - 请先确认文件来自 `https://github.com/zalelew/psst/releases`，并对照该版本发布说明核验 `Psst.zip` 的 SHA-256 摘要。
   - 确认来源与文件无误且决定继续时，请按 [Apple 官方安全打开指引](https://support.apple.com/en-us/102445)：尝试打开后，前往 **系统设置 → 隐私与安全性 → 仍要打开**。
   - 若系统提示应用已损坏、含恶意软件或校验失败，请立即停止安装。请勿关闭 Gatekeeper 或批量清除隔离属性。
5. **第一次成功验证**：右键点击菜单栏猫爪图标 → **快速收纳应用（免授权）** → 勾选任意运行中的菜单栏软件，该图标会立刻从顶部消失，左键点击猫爪即可在毛玻璃收纳框中看到它。

### 权限与隐私说明

| 权限项 | 用途 | 拒绝或暂不授权的影响 |
|---|---|---|
| **免授权（默认）** | 通过右键菜单或空框 `+` 勾选收纳/恢复应用、展开收纳框、内部 `⌘` 排序、拖出恢复与重启记忆。 | 以上功能 100% 正常可用。 |
| **辅助功能 / 系统与 App 保护覆盖** | 解锁按住 `⌘` 直接拖入外部菜单栏图标与收纳框内原位左/右键点击。在 macOS 27.3+ 可自由选择 **方式一（仅添加菜单栏需要使用的软件）** 或 **方式二（完全访问权限）**。 | 点击收纳框图标时会临时将该单个图标展露在顶部菜单栏供直接操作，不阻塞使用。 |
| **屏幕录制（可选）** | 采集软件在菜单栏上的原版单色图腾（含动态文字状态）展示于收纳框。 | 自动改用各软件清晰的应用图标展示，不影响任何收纳和交互。 |

> **升级后重授提示**：因发布包采用 ad-hoc 签名，版本更新后二进制哈希会变化；升级完成如遇 `⌘` 拖入失效，请在 **系统设置 → 隐私与安全性 → 辅助功能（或系统与App保护覆盖）** 中重新开关一次 Psst!。

### 应用内更新与彻底卸载

- **应用内签名更新**：右键 Psst! → **检查更新…**，或勾选 **自动检查更新**。更新器基于 Sparkle 2，启用了包解压前 EdDSA 验签（`SUVerifyUpdateBeforeExtraction`）、签名更新清单（`SURequireSignedFeed`）与 Bundle ID 强校验（`SURequireFeedBundleIdentifier`）。注意：独立 EdDSA 签名用于保护后续更新包的完整性与来源，不能替代首次下载时的 Apple Developer ID 开发者身份认证。
- **彻底卸载**：右键 Psst! → **退出 Psst!**（全部已隐藏图标立即恢复）→ 将 `/Applications/Psst!.app` 移入废纸篓；如需清除本地配置，可执行：
  ```bash
  defaults delete com.psst.menubar
  ```

---

## 核心功能与日常操作

### 不展开收纳框，拖入即收纳
- **已开启交互授权**：按住 **`Command (⌘)`** 将顶部任意第三方图标拖到 Psst! 猫爪接收区，图标平滑放大至 `1.10×` 且不引起周围图标抖动；松手即收纳并触发回弹，拖离接收区则取消。
- **零权限快速收纳**：右键 Psst! → **快速收纳应用（免授权）**，或点击空收纳框右侧 **`+`** 直接勾选。

### 自适应独立收纳框与原生交互
- **展开与自适应**：左键点击猫爪（展开态精确水平镜像朝左），紧贴菜单栏正下方展开毛玻璃收纳框；宽度随图标数量与真实宽度平滑伸缩，自动避让屏幕边缘和刘海，支持多显示器及超宽横向滚动。
- **原生点击**：左键/右键点击图标保留原软件菜单与弹窗，绝不移动常规主窗口位置。
- **内部排序与拖出恢复**：在展开的收纳框内按住 **`⌘`** 横向拖动可实时让位排序并自动记忆；向上拖回顶部菜单栏（或拖出收纳框边缘）即恢复常驻显示。

### 右键极简菜单与「关于 Psst!」
右键（或 `Control` + 左键）点击 Psst! 图标：
- 权限状态摘要与双路径授权引导
- **快速收纳应用（免授权）** 子菜单
- **自动折叠**开关与延迟预设（`300ms` / `500ms（默认）` / `1s` / `2s` / `3s`）
- **开机自启动**（基于 macOS 原生 `SMAppService.mainApp`）
- **检查更新…** 与 **自动检查更新** 开关
- **关于 Psst!…**（查看应用图标、版本与构建号、开发者 `Zale`、版权声明、GitHub 项目主页入口，以及离线内置的完整 `LICENSE` 与 `NOTICE`）
- **退出 Psst!**

---

## 本地构建与二次开发

需 macOS 13+ 与 Xcode 或 Xcode Command Line Tools（`swift`、`iconutil`、`codesign`、`rsync`）。以下命令适用于 `main` 分支及 `v*` 发布标签：

```bash
git clone https://github.com/zalelew/psst.git
cd psst

# 运行全部 19 套单元测试
./scripts/run_tests.sh

# Release 编译、嵌入 Sparkle 与许可文件并签名输出 ./build/Psst!.app
./scripts/build_app.sh
```

### 核心代码入口

| 路径 | 职责说明 |
|---|---|
| `Sources/Psst/main.swift` | `.accessory` 纯菜单栏应用入口与内核级单实例锁 |
| `Sources/PsstCore/Controller/PsstCoordinator.swift` | 总协调器，编排隐藏引擎、收纳框、拖拽、菜单、更新器与关于窗口 |
| `Sources/PsstCore/Engine/MacOS27VisibilityEngine.swift` | macOS 27+ 精准隐藏引擎、全机进程防误藏白名单与单应用临时放行 |
| `Sources/PsstCore/Engine/PermissionManager.swift` | 辅助功能 / 保护覆盖三档检测与双路径悬浮引导面板 |
| `Sources/PsstCore/UI/AdaptiveTrayPanel.swift` | 自适应毛玻璃独立收纳框、边缘/刘海钳位、内部 `⌘` 排序与拖出恢复 |
| `Sources/PsstCore/UI/AboutWindowController.swift` | 「关于 Psst!」弹窗与离线 `LICENSE` / `NOTICE` 查阅器 |
| `Sources/PsstCore/Update/UpdateManager.swift` | Sparkle 2 签清单自动更新与语义化版本/构建号防回退校验 |
| `version.env` | 版本号、构建号、Sparkle 清单地址与 EdDSA 公钥单一事实源 |

> **衍生发行版提醒**：如果你基于本仓库二次分发并开启自动更新，请务必修改 `version.env` 中的 `PSST_BUNDLE_ID`、`PSST_FEED_URL` 与 `PSST_PUBLIC_ED_KEY`，使用你自己的应用身份与 EdDSA 密钥对，避免用户被更新回上游版本。

贡献方式见 [CONTRIBUTING.md](./CONTRIBUTING.md)，安全漏洞请按 [SECURITY.md](./SECURITY.md) 走私下报告渠道。

---

## 许可、来源与反馈

Psst! 基于 [MIT License](./LICENSE) 开源；包含 Sparkle 在内的第三方组件版权与许可声明见 [NOTICE](./NOTICE)，并已随应用打包至 `Psst!.app/Contents/Resources/`，可在 **关于 Psst! → 许可与声明** 中离线查阅。

> 复制或分发本软件的副本或实质性部分时，请保留原版权声明和许可声明。建议随附完整 MIT 文本。也欢迎保留原仓库链接和项目致谢。

**问题反馈**：如果展开收纳框后无法正常点击某个菜单栏软件，请前往 [Issues](https://github.com/zalelew/psst/issues/new/choose) 提交反馈，并附上 macOS 版本、Psst! 版本与构建号、涉及的应用名和复现步骤。
