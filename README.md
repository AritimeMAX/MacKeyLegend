# MacKeyLegend

超轻量、零第三方依赖的原生 macOS 菜单栏工具（Swift + AppKit + SwiftUI），整合两大日常刚需：

1. **Windows 键盘接 Mac 键位速查**：解决分不清 `⌘ ⌥ ⌃ ⇧ ⌫ ⌦` 等符号与快捷键对应关系的问题，支持实时按键高亮与 Win/Alt 互换切换。
2. **类 Snipaste 轻量截图 / 标注 / 贴图 / 离线 OCR**：`F1` 冻结当前屏框选截图并直接复制到剪贴板，支持基础标注、可拖动文本批注、`F3` 置顶贴图与本地 Vision OCR 浮窗。

---

## 核心特性

### 1. 菜单栏键位速查（`⌘⌥` / `F2`）
- **常驻菜单栏（`LSUIElement`）**：不占 Dock 栏，运行内存约 18 MB，支持 **`F2`** 全局快捷键一键打开/收起。
- **双栏首屏一屏展示**：左上角带 `MacKeyLegend` 蓝色键帽 Logo，左栏修饰键 + 常见符号、右栏高频快捷键，自动钳位屏幕边缘不溢出，中间采用高对比度高亮白卡展示。
- **实时按键高亮**：打开面板时按下 Windows 键盘修饰键，对应 Mac 符号条目实时高亮（基于 `NSEvent` `.flagsChanged`，无需辅助功能权限）。
- **Win / Alt 互换切换**：一键切换默认映射与系统设置互换后的映射，状态自动持久化。
- **右键亮度滑块 & 退出**：右键面板或菜单栏图标，可实时拖动滑动条调节背景亮度（默认 `0.86`），或执行 `F1/F2/F3` 与退出应用。
- **开机自启**：面板底部一键管理 `~/Library/LaunchAgents/com.local.MacKeyLegend.plist`，并在启动时自动校验同步当前应用路径。

### 2. 类 Snipaste 截图、标注、贴图与 OCR
- **全局快捷键**（基于 Carbon `RegisterEventHotKey`，无需辅助功能权限）：
  - `F1`：冻结鼠标所在显示器并进入全屏选区（硬件加速背景层 + 十字准星光标）。
  - `F2`：打开 / 收起 Mac 键位速查面板。
  - `F3`：将当前剪贴板中的图片或纯文本直接生成置顶贴图。
- **选区与标注工具条**：
  - 8 向手柄微调尺寸、拖动移动选区、左上角实时像素尺寸显示。
  - **标注工具**：矩形、箭头、画笔、马赛克（`CIPixellate` 缓存加速）、**文本**（写完后可直接拖动位置、双击重新编辑），支持 6 色切换与 `⌘Z` 撤销。
  - **大号工具栏与悬浮动画**：支持按钮悬浮微缩放与高亮过渡；支持 Snipaste 风格右键逐级取消（取消文本 → 退回选区 → 清除选区 → 退出截图）。
  - **快捷动作**：`Enter` / `⌘C` / 双击选区直接复制到剪贴板；支持导出 PNG 与一键贴图。
- **离线 OCR 与原生翻译浮窗**：
  - 调用 macOS 原生 `Vision`（支持简繁中文与英文离线识别）与 macOS 15+ 原生 `Translation` 离线翻译框架。
  - 点击工具条 `OCR` 或 **`译`**，在选区右侧弹出可编辑浮窗；支持 **自动 / 英→中 / 中→英 / 日→中 / 韩→中** 语向切换，并可单独复制原文或译文。
- **置顶贴图悬浮窗**：
  - 始终置顶，支持左键拖动、滚轮等比缩放、`⌘C` 复制、右键另存为 PNG、`Esc` 或右键关闭。

---

## 系统要求

- macOS 14.0+（使用 `ScreenCaptureKit` 与 `Vision`）
- Xcode Command Line Tools（用于本地源码编译）

---

## 构建与安装

```bash
git clone https://github.com/AritimeMAX/MacKeyLegend.git
cd MacKeyLegend
chmod +x build.sh

# 编译并直接安装到 /Applications/MacKeyLegend.app
./build.sh --install

# 启动
open /Applications/MacKeyLegend.app
```

其他构建选项：
- `./build.sh`：构建到 `build/MacKeyLegend.app`
- `./build.sh --release`：构建并打包 `build/MacKeyLegend-1.1.0-macOS.zip`

> **提示**：
> - 首次按 `F1` 截图时，请在「系统设置 → 隐私与安全性 → 屏幕录制」中允许 `MacKeyLegend`。
> - 若需要在频繁重新编译开发时避免 macOS TCC 重复要求屏幕录制授权，可在登录钥匙串中创建名为 `MacKeyLegend Local Signer` 的本地代码签名证书，`build.sh` 会自动识别并使用该证书固定签名。

---

## 目录结构

```text
MacKeyLegend/
├── Sources/
│   ├── main.swift                 # 菜单栏入口、键位速查视图与 ViewModel
│   ├── HotKeyManager.swift        # Carbon 全局 F1/F3 热键
│   ├── ScreenCaptureService.swift # ScreenCaptureKit 抓屏与显示缓存
│   ├── CaptureOverlayWindow.swift # 全屏冻结选区、标注工具条与文本拖动
│   ├── AnnotationModels.swift     # 标注数据结构与高分合成渲染
│   ├── PinWindowManager.swift     # 置顶贴图悬浮窗（拖动/缩放/右键菜单）
│   ├── OCRService.swift           # Vision 离线 OCR 与结果展示浮窗
│   └── ToastHUD.swift             # 轻量底部 HUD 提示
├── Resources/
│   └── AppIcon.icns               # 原生 macOS 应用图标
├── .github/workflows/build.yml    # GitHub Actions 自动构建
├── build.sh                       # 一键编译 / 安装 / 打包脚本
└── LICENSE                        # MIT License
```

## License

[MIT](./LICENSE)
