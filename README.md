# LumiShot

一款完全免费、开源、本地离线的 macOS 原生截图 / 标注 / 美化 / 贴图 / OCR / 滚动长截图 / 录屏工具（基于原生 Swift + AppKit + ScreenCaptureKit + Vision 构建，支持 Apple Silicon 与 Intel Mac，需 macOS 14.0+）。

![LumiShot 截图标注与放大镜取色](docs/images/hero-capture.png)

---

## 核心特性

![LumiShot v1.1 全能特性总览](docs/images/workflow-showcase.png)

- **区域 & 窗口智能截图**：鼠标悬停自动识别高亮窗口，单击选中或拖拽框选；支持 8 锚点缩放、方向键 1px 微调（`Shift` + 方向键 10px）。
- **实时像素放大镜 & 取色器**：显示精准坐标与 HEX 色值，按 `C` 键一键复制颜色。
- **可二次编辑的完整标注工具**：矩形、椭圆、箭头、直线、画笔、荧光笔、**像素马赛克 + 高斯模糊**双打码、自动递增序号、**纯文字 / 底色标签文字**。单击已有标注即可选中拖动、改色改粗细、双击改文字或按 `Delete` 单独删除，支持 `⌘Z` / `⇧⌘Z` 撤销重做。
- **一键截图美化**：内置 8 套精选渐变背景、可调边距/圆角/阴影以及可选 macOS 红黄绿窗口标题栏，支持从截图工具栏、贴图、长截图、历史记录或剪贴板一键进入。
- **桌面置顶贴图（Pin）**：悬浮置顶显示，支持拖拽、滚轮缩放、`⌥ + 滚轮` 调透明度、双击复制、右键美化/OCR/保存/还原、`ESC` 关闭。
- **离线 OCR & 二维码识别**：调用 macOS 原生 Vision 框架，支持中英文离线高精度识别与二维码解析，网址一键打开。
- **滚动长截图 + 侧边实时预览**：自动识别并跳过固定顶栏/底栏与重复帧，选区旁实时展示拼接缩略图，滑太快实时提醒；支持手动滚动（无需辅助功能权限）与一键自动滚动。
- **屏幕录制（MP4 / GIF + 系统内录）**：支持区域/全屏录屏、**3-2-1 倒计时**、原生系统内部声音录制（无需虚拟声卡）、可选同步录制麦克风、暂停/继续无缝衔接、导出 H.264 MP4 或高画质 GIF 动图；录屏完成后右下角滑出**可拖拽迷你预览浮窗**，按住缩略图即可直接拖进微信/飞书/Notion/桌面。
- **截图历史记录 + 开机自启 + 检查更新**：自动保留最近 20 条截图记录防剪贴板覆盖；支持 macOS 原生开机登录自启动；菜单栏一键检查 GitHub Releases 新版本。

### 一键截图美化效果
![LumiShot 一键截图美化](docs/images/beautify-showcase.png)

---

## 安装与使用

### 方式一：下载 `.dmg` 安装包（推荐）
1. 在 [Releases 页面](https://github.com/pikecode/LumiShot/releases) 下载最新 `LumiShot-*-universal.dmg`，打开后将 `LumiShot.app` 拖进 `Applications`（应用程序）文件夹。
2. **首次打开解除 macOS 未公证提示**：
   由于本项目完全免费开源，暂未购买每年 $99 的苹果开发者公证证书，从网络下载后首次打开可能会看到“无法验证开发者”或“已损坏”提示。打开「终端」执行一次以下命令即可正常打开：
   ```bash
   xattr -cr /Applications/LumiShot.app
   ```
3. 打开 LumiShot 后，顶部菜单栏会出现相机取景框图标，按 **`Option + A` (`⌥A`)** 即可开始截图。
4. 首次截图或录屏时，请在 **「系统设置 → 隐私与安全性 → 录屏与系统录音」** 中勾选 **LumiShot**（如刚勾选未生效，重启一次 LumiShot 即可）。

### 方式二：从源码本地编译（无需任何权限绕过）
只需安装过 macOS Command Line Tools（`xcode-select --install`）：
```bash
git clone https://github.com/pikecode/LumiShot.git
cd LumiShot
./scripts/bundle.sh --install
```

---

## 默认快捷键（均可在设置中自定义）

| 功能 | 默认快捷键 |
| :--- | :--- |
| 区域 / 窗口截图 | `⌥A` (`Option + A`) |
| 滚动长截图 | `⌥S` (`Option + S`) |
| 区域录屏 | `⌥R` (`Option + R`) |
| 截图 OCR 文字识别 | `⌥O` (`Option + O`) |
| 从剪贴板贴图 | `⌥V` (`Option + V`) |

---

## 开发者构建命令

```bash
# 运行核心逻辑自检测试（快捷键、标注命中与渲染、美化、版本比较、滚动拼接）
swift run LumiShotSelfTest

# 编译当前架构并安装到 /Applications
./scripts/bundle.sh --install

# 编译 Universal 通用版 (Apple Silicon + Intel) 并生成可分发的 .dmg 镜像
./scripts/bundle.sh --universal --dmg
```

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源，可自由免费使用、修改与分享。
