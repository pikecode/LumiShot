<div align="center">

# LumiShot

**免费开源、100% 本地离线的 macOS 原生截图 / 标注 / 美化 / 贴图 / OCR / 滚动长截图 / 录屏工具**

[![Release](https://img.shields.io/github/v/release/pikecode/LumiShot?style=flat-square&color=blue)](https://github.com/pikecode/LumiShot/releases)
[![macOS](https://img.shields.io/badge/macOS-14.0%2B-black?style=flat-square&logo=apple)](https://github.com/pikecode/LumiShot/releases)
[![Architecture](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-success?style=flat-square)](https://github.com/pikecode/LumiShot/releases)
[![Swift](https://img.shields.io/badge/Swift-Native%20AppKit-F05138?style=flat-square&logo=swift&logoColor=white)](https://github.com/pikecode/LumiShot)
[![License: MIT](https://img.shields.io/badge/License-MIT-green?style=flat-square)](LICENSE)

**简体中文** | [English](README_EN.md) · [下载最新版 DMG](https://github.com/pikecode/LumiShot/releases/latest) · [更新日志](CHANGELOG.md)

</div>

![LumiShot 截图标注与放大镜取色](docs/images/hero-capture.png)

---

## 核心特性

![LumiShot 全能特性总览](docs/images/workflow-showcase.png)

- **区域 & 窗口智能截图**：鼠标悬停自动识别高亮应用窗口，单击选中或拖拽自由框选（按住 `Shift` 锁定 1:1 正方形）；支持**延时 3 秒 / 5 秒截图**、多显示器选区互斥、快捷键冲突主动提醒、8 锚点缩放、方向键 1px/10px 微调，以及 **`⇧⌘S` 一键快速保存**与**复制自动保存**。
- **实时像素放大镜 & 取色器**：选区时实时显示 11×11 像素网格、坐标尺寸与 HEX 色值，按 `C` 键一键复制当前颜色。
- **可二次编辑的完整标注工具**：矩形 (`R`)、椭圆 (`E`)、箭头 (`A`)、直线 (`L`)、画笔 (`P`)、荧光笔 (`H`)、**像素马赛克 (`M`) + 高斯模糊 (`B`)** 双隐私打码（支持画笔涂抹与**矩形框打码** / `Shift` 拖拽）、自动递增序号 (`N`)、**支持 `Shift+Enter` 换行的纯文字 / 底色标签文字 (`T`)**。绘制形状时按住 `Shift` 锁定正方形/正圆/45°对齐；单击已有标注可移动、**拖拽四角/起止端点缩放**、改色/粗细、双击改文字或 `Delete` 单删；所有操作均支持完整 `⌘Z` / `⇧⌘Z` 撤销重做，并自动记忆常用标注样式。
- **一键截图美化**：内置 8 套精选渐变背景、可调边距/圆角/阴影以及可选 macOS 深/浅色红黄绿窗口标题栏，支持从截图工具栏、贴图、长截图、历史记录或剪贴板一键进入。
- **桌面置顶贴图（Pin）**：无边框悬浮置顶显示，跨桌面空间不丢失；支持直接粘贴 Finder 复制的图片原文件、拖拽移动、滚轮缩放、`⌥ + 滚轮` 调透明度、双击复制、右键美化/OCR/保存/还原。
- **离线 OCR & 二维码识别**：调用 macOS 原生 Vision 框架，支持中英文高精度离线文字识别与二维码解析，识别到网址可一键在浏览器打开。
- **滚动长截图 + 侧边实时预览 + 快速裁边**：自动识别并跳过固定顶栏/底栏与重复帧，选区旁实时展示拼接缩略图，滚动过快实时提醒，预览窗支持顶部/底部快速裁边；支持手动匀速滚动（无需辅助功能权限）与一键自动滚动。
- **屏幕录制（MP4 / GIF + 系统内录 + 演示特效）**：支持区域/全屏录屏、**3-2-1 倒计时**、菜单栏实时计时、原生系统内部声音录制（无需虚拟声卡）、可选同步录制麦克风、可选**点击高亮涟漪与按键提示**、暂停/继续无缝衔接、GIF 动态真实帧间隔；录屏完成后右下角滑出**可拖拽迷你预览浮窗**，支持 **MP4 一键转 GIF** 并直接拖进微信/飞书/Notion/桌面。
- **截图历史记录 + 开机自启 + 双语界面 + 检查更新**：后台异步保存最近 20 条截图记录防止剪贴板覆盖；支持中/英双语切换、单实例防多开保护、macOS 原生登录自启动与 GitHub Releases 检查更新。

### 一键截图美化效果
![LumiShot 一键截图美化](docs/images/beautify-showcase.png)

---

## 安装与上手

### 方式一：下载 `.dmg` 安装包（推荐）
1. 前往 [Releases 页面](https://github.com/pikecode/LumiShot/releases/latest) 下载 `LumiShot-*-universal.dmg`（同时支持 Apple Silicon M1–M4 与 Intel Mac，需 macOS 14.0+）。
2. 双击打开 `.dmg`，将 `LumiShot.app` 拖入右侧的 `Applications`（应用程序）文件夹。
3. **首次打开解除 macOS 未公证提示**：
   由于本项目完全免费开源，未购买每年 $99 的苹果开发者公证证书，从网络下载后首次打开可能会看到“无法验证开发者”或“已损坏”提示。打开「终端」执行一次以下命令即可正常打开：
   ```bash
   xattr -cr /Applications/LumiShot.app
   ```
4. 打开后顶部菜单栏会出现相机取景框图标，按下 **`Option + A` (`⌥A`)** 即可开始截图！

### 方式二：从源码本地编译（无需解除隔离标记）
只需安装过 macOS Command Line Tools（`xcode-select --install`）：
```bash
git clone https://github.com/pikecode/LumiShot.git
cd LumiShot
./scripts/bundle.sh --install
```

---

## 快捷键与操作技巧速查

### 1. 全局快捷键（均可在设置中自定义）
| 功能 | 默认快捷键 | 说明 |
| :--- | :---: | :--- |
| 区域 / 窗口截图 | `⌥A` | 呼出选区与标注界面 |
| 滚动长截图 | `⌥S` | 框选后进入滚动拼接 |
| 区域录屏 | `⌥R` | 框选后录屏（录制中再按一次立即停止保存） |
| 截图 OCR 文字识别 | `⌥O` | 框选后直接离线识别文字 |
| 从剪贴板贴图 | `⌥V` | 将剪贴板中的图片置顶贴到桌面 |

### 2. 截图与标注界面内快捷操作
| 操作 | 效果 |
| :--- | :--- |
| `C` | 复制鼠标当前悬停像素的 HEX 色值（如 `#2EADFF`） |
| `Enter` / 双击选区 | 完成并复制截图到剪贴板 |
| `⌘S` / `⇧⌘S` / `⌘C` | 弹出保存框 / 快速静默保存到默认目录 / 复制到剪贴板 |
| `R` `E` `A` `L` `P` `H` `M` `B` `N` `T` `V` | 选区后单键快速切换标注工具（矩形/椭圆/箭头/直线/画笔/荧光笔/马赛克/模糊/序号/文字/选择） |
| 按住 `Shift` 拖拽 | 框选/矩形/椭圆锁定 1:1 等比；直线/箭头 45° 吸附；马赛克/模糊切换矩形框打码 |
| `Shift + Enter`（文字编辑中） | 文字标注内换行（`Enter` 确认提交） |
| `⌘Z` / `⇧⌘Z` | 完整撤销 / 重做（支持绘制、移动、缩放、改色、改字、删除） |
| 单击已有标注（未选绘制工具时） | 选中该标注（可拖动移动、改色、改粗细） |
| 双击已有文字标注 | 重新打开输入框编辑文字内容 |
| `Delete` / `Backspace` | 单独删除当前选中的标注 |
| `方向键` / `Shift + 方向键` | 选区（或选中标注）1px / 10px 精准微调 |
| 右键 / `ESC` | 重置选区 / 取消截图 |

### 3. 桌面贴图（Pin）快捷操作
| 操作 | 效果 |
| :--- | :--- |
| 鼠标拖拽 | 自由移动贴图位置 |
| 鼠标滚轮 / 触控板双指滑动 | 平滑缩放贴图尺寸（20%～500%） |
| `⌥` + 滚轮 | 调节贴图窗口透明度（25%～100%） |
| 双击贴图 / `⌘C` | 复制贴图到剪贴板 |
| `⌘0` | 还原 100% 原始尺寸与不透明度 |
| 右键菜单 | 复制、保存、**一键美化**、OCR、识别二维码、关闭 |
| `ESC` / `⌘W` | 关闭当前贴图 |

---

## 权限与隐私安全说明

> **隐私承诺：LumiShot 100% 本地离线运行，不包含任何广告、统计埋点或数据上传。** 所有截图、历史记录、OCR 识别与录屏均仅在你的 Mac 本地完成（仅在你手动点击「检查更新」时才会访问 GitHub Releases 公开接口）。

| 系统权限 | 是否必需 | 用途说明 |
| :--- | :---: | :--- |
| **录屏与系统录音** | 必需 | 截取屏幕画面、滚动长截图以及原生录制系统内部声音 |
| **麦克风** | 可选 | 仅当你勾选「同时录制麦克风声音」时才需要 |
| **辅助功能** | 可选 | 仅当在滚动长截图里点击「自动滚动」或开启录屏「快捷键按键提示」时才需要；**手动滚轮滚动与基础录屏均不需要此权限** |

---

## 常见问题（FAQ）

<details>
<summary><b>1. 按下 Option + A (⌥A) 没反应？</b></summary>

通常是因为其他正在运行的软件（例如旧版 iShot、微信、QQ 等）占用了 `⌥A` 快捷键。你可以退出冲突软件，或点击顶部菜单栏 LumiShot 图标 →「偏好设置...」，为截图自定义一个不冲突的快捷键。
</details>

<details>
<summary><b>2. 升级覆盖安装新版后，突然截不到屏幕内容或只看到桌面壁纸？</b></summary>

由于免费开源版使用本地 ad-hoc 签名，覆盖安装新版后 macOS 可能会把旧权限记录标记为失效。解决方法：
1. 打开 **系统设置 → 隐私与安全性 → 录屏与系统录音**；
2. 选中旧的 `LumiShot` 点击下方 **减号 (`-`)** 移除，再点 **加号 (`+`)** 重新添加 `/Applications/LumiShot.app` 并勾选；
3. 从菜单栏退出并重新打开 LumiShot 即可。
</details>

<details>
<summary><b>3. 滚动长截图如何获得最佳拼接效果？</b></summary>

- 框选区域时尽量覆盖有文字/图片的主体内容，避开纯空白大边距；
- 手动滚动时保持**匀速向下**（不要一次猛滑超过一屏），配合右侧实时缩略图观察拼接状态；
- 若出现橙色「滚动过快」提示，只需略微放慢速度或轻微往上回滚一点即可自动续接。
</details>

<details>
<summary><b>4. 录屏时想同时录麦克风声音有什么要求？</b></summary>

- **系统内部声音（内录）**：基于 macOS 原生 ScreenCaptureKit，无需安装 BlackHole 等任何第三方虚拟声卡，在 macOS 14+ 即可开箱即用；
- **同时录制麦克风**：使用 macOS 15+ 原生 `ScreenCaptureKit` 麦克风采集能力，需 macOS 15 及以上系统并在设置中授予麦克风权限。
</details>

---

## 开发者构建命令

```bash
# 运行核心逻辑自检测试（快捷键、标注命中与渲染、高斯模糊、美化、版本比较、滚动拼接）
swift run LumiShotSelfTest

# 编译当前架构并安装到 /Applications/LumiShot.app
./scripts/bundle.sh --install

# 编译 Universal 通用版 (Apple Silicon + Intel) 并生成可分发的 .dmg 镜像
./scripts/bundle.sh --universal --dmg
```

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源，可自由免费使用、修改与分享。如果觉得好用，欢迎给项目点一颗 Star ⭐️！
