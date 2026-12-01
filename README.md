<div align="center">

<img src="docs/images/app-icon.png" width="112" height="112" alt="Quintfold Icon" />

# Quintfold

**五指一收，万窗归位。**  
专为大内存多任务与 AI 多窗口并行开发打造的原生 macOS 应用、窗口与浏览器标签页集中切换面板。  
**完全免费开源（MIT） · 纯本地原生运行 · 零广告零内购**

[![Platform](https://img.shields.io/badge/macOS-14.0%2B-0A84FF?style=flat-square&logo=apple&logoColor=white)](https://github.com/zeyanlikiny-jpg/quintfold/releases/latest)
[![Arch](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-30D158?style=flat-square)](https://github.com/zeyanlikiny-jpg/quintfold/releases/latest)
[![Swift](https://img.shields.io/badge/Swift-5.10%20%C2%B7%20Liquid%20Glass-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![Release](https://img.shields.io/badge/Release-v1.0.0-5E5CE6?style=flat-square)](https://github.com/zeyanlikiny-jpg/quintfold/releases/latest)
[![License](https://img.shields.io/badge/License-MIT-64D2FF?style=flat-square)](LICENSE)

[**立即下载 DMG 安装包**](https://github.com/zeyanlikiny-jpg/quintfold/releases/latest/download/Quintfold-1.0.0-universal.dmg) · [**一行命令安装**](#-快速安装) · [**核心特性**](#-核心特性) · [**手势与快捷键**](#️-手势与快捷键速查) · [**English README**](README.en.md)

</div>

<br />

![Quintfold 主面板总览](docs/images/hero-panel.png)

> **名字由来**：`quint-`（拉丁词根「五」）+ `fold`（收拢）—— 五指在触控板轻轻向内一捏，散落在多台显示器、多个桌面（Spaces）与全屏空间里的应用、具体项目窗口、浏览器标签页与常用脚本便瞬间收拢到眼前。

---

## ⚡ 快速安装

支持 **macOS 14.0 (Sonoma) 及更高版本**（含 macOS 15 Sequoia 与 macOS 26 Tahoe 原生 Liquid Glass），通用二进制同时原生支持 **Apple Silicon (M1–M5)** 与 **Intel** 芯片。

### 方式一：终端一行命令安装（推荐，免拦截秒装）

打开「终端（Terminal）」，复制粘贴以下命令并回车，3 秒即可完成下载、SHA-256 校验、安装到 `/Applications` 并自动启动新手引导：

```bash
curl -fsSL https://raw.githubusercontent.com/zeyanlikiny-jpg/quintfold/main/install.sh | bash
```

### 方式二：下载 DMG 安装包拖拽安装

1. 前往 [**Releases 页面**](https://github.com/zeyanlikiny-jpg/quintfold/releases/latest) 或直接点击下载 [**Quintfold-1.0.0-universal.dmg**](https://github.com/zeyanlikiny-jpg/quintfold/releases/latest/download/Quintfold-1.0.0-universal.dmg)。
2. 双击打开 DMG，将 **`Quintfold.app`** 拖入右侧 **`Applications`** 文件夹。
3. **首次打开提示说明**：若通过浏览器直接下载，macOS Gatekeeper 可能提示「无法验证开发者」。可执行以下任一操作放行（仅首次需要）：
   - 打开 **系统设置 → 隐私与安全性**，滑到底部点击 **「仍要打开」**；
   - 或在终端执行一行命令移除浏览器下载隔离标记：
     ```bash
     xattr -dr com.apple.quarantine /Applications/Quintfold.app && open /Applications/Quintfold.app
     ```

### 方式三：从源码编译安装

需安装 Xcode Command Line Tools（`xcode-select --install`）：

```bash
git clone https://github.com/zeyanlikiny-jpg/quintfold.git
cd quintfold
bash scripts/build_app.sh
open "/Applications/Quintfold.app"
```

---

## 💡 为什么需要 Quintfold？

在 AI 辅助编程与重度多任务时代，我们常常同时开着 **3–5 个 IDE / Agent 项目窗口**、**几十个文档与控制台标签页**、**多个终端会话**，并横跨多块屏幕与多个虚拟桌面。然而系统自带方案存在明显痛点：

| 对比维度 | macOS 自带 `⌘Tab` | 系统五指捏合「聚焦搜索 App」 | **Quintfold** |
| :--- | :--- | :--- | :--- |
| **触控板单手呼出** | 不支持 | 支持，但混杂全机上百个不常用图标 | **原生 4/5 指内捏秒开**，全屏应用内直接浮现不跳桌面 |
| **多窗口精准直达** | 只能切到应用，不能选具体项目窗口 | 不支持窗口级切换 | **角标显示窗口数，悬停展开跨屏/跨桌面全部窗口** |
| **浏览器标签页切换** | 不支持 | 不支持 | **「窗口 → 标签页」两级直达**，支持标题/网址检索与一键关标签 |
| **实时画面预览** | 无 | 无 | **悬停 120ms 滑出实时画面预览卡**，后台标签页带内存缓存预览 |
| **常用脚本 / 文件夹** | 不支持 | 不支持 | **直接把 `.command` 脚本或项目文件夹拖进常用区**，一点即跑 |
| **拼音首字母检索** | 无 | 检索慢且干扰项极多 | **呼出直接敲键盘**（如 `zd` 搜终端、`wx` 搜微信），回车直达窗口 |

---

## ✨ 核心特性

### 1. 原生 4/5 指触控板手势 & 零冲突精准屏蔽
- 基于 `MultitouchSupport.framework` 实时读取触控板硬件多点触控帧，自动过滤四指横滑切桌面与上推调度中心，**零误触**。
- **五指 / 四指在触控板向内捏合**：秒开居中悬浮玻璃大面板（在全屏应用内同样原位浮现，绝不强制跳回主桌面）。
- **五指 / 四指反向张开 / 点击面板外部空白 / `Esc`**：立即丝滑收起面板。
- **保留系统「五指张开显示桌面」**：仅精准屏蔽系统自带的向内捏合「聚焦搜索 App / 启动台」，完整保留 macOS 原生的五指/四指向外张开「显示桌面」跟手动画，且从显示桌面往回捏合恢复窗口时智能防误触。
- **全局热键兜底**：外接普通键鼠时，按 **`⌥ Option + Tab`** 一键呼出或收起；面板内按 **`⌘ + 1~9`** 秒切前 9 个常用置顶项。

---

### 2. 跨显示器 · 跨桌面多窗口切换 & 浏览器标签页实时预览

![多窗口切换与浏览器标签页实时预览](docs/images/window-tab-preview.png)

- **窗口级精准唤醒**：多窗口应用右上角显示蓝底窗口数徽章；左键单击图标秒切最近活跃窗口，**鼠标悬停 0.3 秒（或点击角标 / 右键）**展开所有打开窗口的项目/网页标题列表，点选只唤醒那一个目标窗口，也可在列表内一键关闭多余窗口。
- **多显示器 + 多桌面（Spaces）全覆盖**：完整枚举所有显示器与非当前桌面上的窗口，每行清晰标注 `显示器名 · 桌面 N / 当前桌面 / 全屏`，点击直接跨屏跨桌面跳转。
- **浏览器标签页两级直达**：
  - Safari、Chrome、Comet、Edge、Brave 通过 Apple Events 读取每个窗口下的**全部标签页标题与网址**；Arc、ChatGPT Atlas、Firefox 等通过辅助功能树读取。
  - 右键浏览器图标支持 **「新建窗口」/「新建无痕窗口」**，直接在当前桌面打开并聚焦。
- **悬停 120ms 实时页面预览卡**：鼠标移至任意窗口或标签页行，侧边弹簧滑出高清页面预览卡（当前窗口/标签页显示**实时画面**，后台标签页显示**上次浏览缓存画面**，点击预览卡即可切换）。

---

### 3. 极简双分区（常用置顶 + MRU 运行中）& 脚本/文件夹一键运行
- **常用置顶区（Pinned）**：把下方「正在运行」的应用直接往上拖即可固定到常用区，区内自由拖拽排序，拖回下方即取消置顶；未运行的应用点击直接启动，运行中的亮起绿点（当前前置应用显示蓝色指示条）。
- **脚本与文件夹也能置顶**：
  - 直接从访达（Finder）把 `.command` / `.sh` 脚本、项目文件夹或任意文档拖进常用区（先拖起文件再按 `⌥Tab` 呼出松手，或点右上角 `⋯` → `添加文件或文件夹到常用…`）。
  - 脚本图标带绿色 `▶` 标记，点击即在终端运行；缺少执行权限或带下载隔离标记时会自动询问一键修复（`chmod +x` + 去除隔离属性）。
  - 支持右键菜单：**在终端中打开所在文件夹 / 用编辑器编辑脚本 / 在访达中显示 / 复制路径 / 自定义显示名称**；文件移动或改名后通过 Bookmark 自动追踪不丢失。
- **正在运行区（Running）**：只展示真正有界面的桌面程序（自动剔除后台 Helper 与虚拟机壳进程），严格按**最近使用活跃度（MRU）**动态排在最前。

---

### 4. 无感拼音首字母搜索 & Liquid Glass 浅深双色 + 中英双语

![即打即搜与浅色双语界面](docs/images/search-and-light.png)

- **呼出即敲，回车直达**：无需点击搜索框，面板弹出后直接敲击键盘，支持**中文、英文、全拼与拼音首字母**（例如输入 `zd` 搜「终端」、`wx` 搜「微信」），按优先级同时检索：
  1. 已打开的**具体窗口标题与浏览器标签页标题 / 网址**（按 `Enter` 直接跳到首项窗口/标签页）
  2. 常用置顶项（含脚本、文件夹）与正在运行的应用
  3. 本机其他尚未启动的已安装应用（点击直接启动）
- **Liquid Glass 原生质感**：macOS 26+ 采用系统原生 `NSGlassEffectView` 液态玻璃材质，macOS 14/15 自动回退高透毛玻璃。
- **双指横滑切换分类**：顶部提供 `全部 / 常用 / 运行中 / 窗口 / 应用` 五大胶囊分类，支持**触控板双指左右滑动切换**，右键任意胶囊可「设为默认打开分类」。
- **浅色 / 深色 / 自动外观 & 中英双语**：右上角 `◐` 一键切换浅色、深色或跟随系统；`⋯ → 语言 Language` 支持 **简体中文 / English / 自动** 即时无感切换。

---

### 5. 交互式动画新手引导（7 步零门槛上手）

![交互式动画新手引导](docs/images/onboarding-guide.png)

- 首次启动自动弹出分步动画引导：**欢迎 → ① 辅助功能权限 → ② 屏幕录制权限 → ③ 浏览器标签页授权 → ④ 亲手试呼出与收起 → ⑤ 7 个核心操作动画演示 → 完成**。
- 左侧实时循环播放手把手动画演示，右侧实时检测权限状态——系统设置里开关一打开，引导页自动打 `✓` 并切回前台；开启屏幕录制重启进程后也会自动续接引导进度。
- 随时在面板右上角点击 `?` 或菜单栏图标右键打开「新手引导 / 操作提示」。

---

## ⌨️ 手势与快捷键速查

| 操作场景 | 触控板手势 / 鼠标动作 | 键盘快捷键 |
| :--- | :--- | :--- |
| **呼出面板** | 四指或五指向内捏合 / 左键点击菜单栏图标 | `⌥ Option + Tab` |
| **收起面板** | 四指或五指反向张开 / 点击面板外部空白处 | `Esc` 或 `⌥ Option + Tab` |
| **秒切前 9 个常用项** | 单击对应常用图标 | `⌘ Command + 1 ~ 9` |
| **展开多窗口 / 标签页列表** | 鼠标悬停图标 `0.3s` / 点击右上角窗口数徽章 | — |
| **查看窗口实时预览卡** | 在窗口/标签页列表或搜索结果行悬停 `120ms` | — |
| **切换顶部五大分类胶囊** | 双指在触控板左右滑动 / 点击胶囊 | — |
| **搜索并直达首个窗口/应用** | 呼出面板后直接打字 | `↵ Enter` |
| **置顶 / 排序 / 取消置顶** | 正在运行拖到上方置顶；常用区内拖拽排序；往下拖取消置顶 | — |
| **打开菜单栏设置** | 右键（或 `⌃ Control` + 左键）点击菜单栏图标 | — |

---

## 🔒 权限说明与隐私安全

Quintfold 是 **100% 纯本地原生应用**，不包含任何联网请求、统计埋点、广告或云端传输代码：

1. **辅助功能权限（必需）**：用于枚举各应用在多显示器/多桌面上的窗口标题，并在点选时精准聚焦对应窗口。
2. **屏幕录制权限（推荐，可选）**：仅用于鼠标悬停窗口行时截取目标窗口预览缩略图；后台标签页预览图**仅缓存在内存**中，绝不写入磁盘。未开启时仍可正常使用所有窗口与标签页切换功能。
3. **自动化 / Apple Events（可选）**：仅在你使用 Safari / Chrome / Edge / Brave / Comet 等浏览器时，按需请求读取标签页标题与切换标签页权限。

---

## 🛠️ 调试与卸载

### 排查多屏窗口识别

如需查看当前各应用被识别到的窗口及所在显示器/桌面编号，可在终端运行诊断模式：

```bash
"/Applications/Quintfold.app/Contents/MacOS/Quintfold" --dump-windows
```

### 一键干净卸载（自动恢复系统默认五指手势）

```bash
curl -fsSL https://raw.githubusercontent.com/zeyanlikiny-jpg/quintfold/main/install.sh | bash -s -- --uninstall
```

---

## 📄 开源协议

本项目基于 [MIT License](LICENSE) 开源。欢迎提交 Issue 与 Pull Request！
