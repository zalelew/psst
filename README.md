<p align="center">
  <strong>简体中文</strong> · <a href="./README_EN.md">English</a>
</p>

<p align="center">
  <img src="./Resources/PsstV2Assets/Assets.xcassets/AppIcon.appiconset/AppIcon-128@2x.png" width="96" height="96" alt="Psst! 应用图标">
</p>

<h1 align="center">Psst!</h1>

<p align="center">
  <strong>Psst! “嘘！”——让菜单栏安静一点，不再为一长串图标苦恼。</strong><br>
  把 Mac 菜单栏里不常用的图标交给小猫收起来，需要时点击猫爪即可找到。
</p>

<p align="center">
  <a href="https://github.com/zalelew/psst/releases/latest/download/Psst.zip"><strong>下载 Mac 版（Psst.zip）</strong></a> ·
  <a href="https://github.com/zalelew/psst/releases/latest">最新版本说明</a> ·
  <a href="./LICENSE">MIT 协议</a>
</p>

<p align="center">
  <sub>支持 macOS 13+（macOS 27+ 原生容器隐藏） · Apple Silicon (<code>arm64</code>) · 纯本地运行 · ad-hoc 签名（未公证）</sub>
</p>

---

## 🐾 看一眼就会用

<p align="center">
  <img src="./docs/assets/hero-showcase-cn.png" width="880" alt="Psst! 菜单栏三步效果对比：收纳前拥挤的菜单栏、收纳 6 个图标后只留猫爪的清爽菜单栏，以及点击展开紧贴菜单栏下方的毛玻璃独立收纳框">
</p>

- **把常驻图标收起来。** 装好打开后，右键菜单栏里的猫爪选 **快速收纳应用（免授权）**，勾一下就能把常驻软件藏起来；开了交互授权，也可以直接按住 `⌘` 把顶栏图标拖到猫爪上。
- **点猫爪随手找到。** 左键点一下猫爪，顶部下方会展开一条毛玻璃收纳框。左键、右键照常打开原软件菜单和弹窗，不会乱搬微信这类软件的主窗口；操作二级菜单时不会提前收起，移开鼠标后自动折叠。
- **随时改顺序或放出来。** 在收纳框里按住 `⌘` 左右拖就能调整顺序，往上拖出框外就放回顶部菜单栏。想彻底停用时直接退出 Psst!，系统会立刻把所有图标原样还给你，哪怕进程意外崩溃也一样。

---

## 🛡️ 告别 macOS 27.3 蓝色「系统与 App 保护覆盖」菜单栏图标

升级到 macOS 27.3 后，只要电脑里运行着窗口管理、剪贴板、快捷键或键鼠增强工具，顶部菜单栏就会多出一颗很显眼的**蓝色「系统与 App 保护覆盖」指示胶囊**（暗底圆角药丸里带亮蓝色叠层指针图标和活跃应用数量）。苹果在系统设置里没有提供关闭或隐藏开关，测试版流传的终端命令在正式版也已经失效，关掉实时活动后顶栏往往还会留下静态的白色叠层指针图标（`AXVisualSupportAgent`）。

<p align="center">
  <img src="./docs/assets/protection-override-cn.png" width="880" alt="macOS 27.3 系统与 App 保护覆盖蓝色菜单栏图标官方样式与启用 Psst! 收纳后的顶栏对比">
</p>

用 Psst! 可以不折腾地让顶栏重新安静下来。

- **自己不开权限，不给顶栏添乱。** 默认免授权就能勾选收纳日常应用，Psst! 自己不向系统申请「系统与 App 保护覆盖」，不会凭空触发这颗蓝胶囊。后面如果为了 `⌘` 拖入和原位点击才开授权，macOS 27.3+ 也支持**只添加菜单栏要用的软件**，不必动辄开放整台 Mac 的完全访问。
- **收纳生效时，顶部蓝胶囊自动藏起。** 只要 Mac 上有其他软件触发了这颗蓝色指示胶囊，用 Psst! 收纳任意常驻图标后，原生容器隐藏生效，顶栏上的蓝胶囊就会跟着一起收起。不用敲终端命令，不用关系统保护，也不用撤掉常用效率工具的权限；退出 Psst! 立刻恢复原样。

---

## 📦 下载与安装

最新稳定版直链 [下载 Psst.zip](https://github.com/zalelew/psst/releases/latest/download/Psst.zip)（仅 Apple Silicon `arm64`，请勿误下 *Source code*），版本说明和 SHA-256 校验值见 [最新发布页](https://github.com/zalelew/psst/releases/latest)。

1. 解压 `Psst.zip`，把 **`Psst!.app`** 拖进 **`/Applications`（应用程序）** 文件夹。在 macOS 27+ 上，系统只对放进「应用程序」文件夹的软件生效菜单栏隐藏。
2. 双击打开 **`Psst!.app`**。它会直接出现在顶部菜单栏，变成一只小猫爪，没有 Dock 图标，也不会弹主窗口。
3. 如果系统提示无法验证开发者，先确认安装包来自 `https://github.com/zalelew/psst/releases` 并对照发布页核对 SHA-256，再按 [Apple 官方安全打开指引](https://support.apple.com/en-us/102445) 前往 **系统设置 → 隐私与安全性 → 仍要打开**。一旦提示文件损坏或校验不符，请立刻停止安装，不要关闭 Gatekeeper 或批量清隔离属性。
4. 右键点击猫爪 → **快速收纳应用（免授权）**，随便勾一个常驻图标试试。图标会马上从顶部消失，左键点猫爪就能在收纳框里找到它。

### 权限按需选择

| 权限 | 用在哪儿 | 不开会怎样 |
|---|---|---|
| **免授权（默认）** | 右键菜单或空框 `+` 勾选收纳与恢复、展开收纳框、`⌘` 调整顺序、拖出放回、记住排列。 | 以上全部正常可用。 |
| **辅助功能 / 系统与 App 保护覆盖** | 解锁按住 `⌘` 直接拖入顶栏图标，以及在收纳框里原位左/右键点击。macOS 27.3+ 可二选一，**只添加菜单栏要用的软件**或开启**完全访问权限**，系统设置下方会弹出悬浮步骤指引。 | 点收纳框图标时，Psst! 会临时把那一个图标放回顶栏方便点击，用完自动收回去。 |
| **屏幕录制（可选）** | 读取原软件在顶部菜单栏里的单色小图标和动态文字状态，放进收纳框展示。 | 改用软件原本的应用图标显示，不影响收纳和点击。 |

> 发布包目前使用 ad-hoc 签名，没有付费 Apple Developer ID 签名也未公证。每次更新版本后，如果发现 `⌘` 拖入暂时失效，去 **系统设置 → 隐私与安全性 → 辅助功能（或系统与 App 保护覆盖）** 把 Psst! 关掉再打开一次就能恢复。

### 更新、卸载与使用边界

- **应用内更新。** 右键猫爪选 **检查更新…** 或勾上 **自动检查更新**。更新器基于 Sparkle 2，解压安装前会自动校验 EdDSA 签名与发布清单（独立 EdDSA 签名用于确认后续更新包未被篡改，不能替代首次下载时的苹果公证）。
- **彻底卸载。** 右键猫爪点 **退出 Psst!**，全部隐藏图标会马上回来，再把 `/Applications/Psst!.app` 拖进废纸篓。如果想连本地设置一起清掉，可以在终端跑一句 `defaults delete com.psst.menubar`。
- **已知边界。** 目前只支持手动勾选或拖入收纳，没有按规则自动分组。预编译包只含 Apple Silicon (`arm64`)，Intel Mac 需要自行源码构建。在 macOS 27.3 原生隐藏激活期间，系统原生机制会同步收起控制中心的实时活动、专注模式、隔空投送和正在播放图标，其中**快速用户切换**已由 Psst! 自动保留。在 macOS 13 到 26 上会自动回退为传统分隔项方案。

---

<details>
<summary><strong>🛠️ 开发者与本地源码构建（Intel Mac 或二次开发请展开）</strong></summary>

需要 macOS 13+ 与 Xcode 或 Command Line Tools（`swift`、`iconutil`、`codesign`、`rsync`），适用于 `main` 分支和 `v*` 标签。

```bash
git clone https://github.com/zalelew/psst.git
cd psst

# 运行全部 19 套单元测试
./scripts/run_tests.sh

# Release 编译、嵌入 Sparkle 与许可文件并输出 ./build/Psst!.app
./scripts/build_app.sh
```

主要逻辑集中在 `Sources/PsstCore/`（包含隐藏引擎、拖拽检测、毛玻璃收纳框、双路径权限引导、关于窗口与 Sparkle 更新器），版本与公钥统一维护在 `version.env`。

如果你基于本仓库二次分发并开启自动更新，请把 `version.env` 里的 `PSST_BUNDLE_ID`、`PSST_FEED_URL` 和 `PSST_PUBLIC_ED_KEY` 换成你自己的应用身份与 EdDSA 密钥对，避免用户被更新回上游版本。参与贡献请看 [CONTRIBUTING.md](./CONTRIBUTING.md)，安全漏洞请通过 [SECURITY.md](./SECURITY.md) 私下报告。

</details>

---

## 📄 开源许可与反馈

Psst! 采用 [MIT License](./LICENSE) 开源，包含 Sparkle 在内的第三方组件声明见 [NOTICE](./NOTICE)，也已经内置进应用包里，在右键 **关于 Psst! → 许可与声明** 可以离线查看。

> 复制或分发本软件的副本或实质性部分时，请保留原版权声明和许可声明。建议随附完整 MIT 文本。也欢迎保留原仓库链接和项目致谢。

遇到某个软件收进收纳框后点不开，欢迎到 [Issues](https://github.com/zalelew/psst/issues/new/choose) 告诉我你的 macOS 版本、Psst! 版本与构建号，以及涉及的软件名。
