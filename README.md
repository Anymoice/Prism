# Prism（棱镜）

**纯 macOS 26.0 (Tahoe)+ 原生 Liquid Glass 全能效率工具套件**（自用非沙盒全权限版）。

采用 **100% Apple 原生框架（Swift 6 + AppKit + SwiftUI）** 与 WindowServer 硬件级光学玻璃（`NSGlassEffectView` / SwiftUI `.glassEffect()` / `GlassEffectContainer`）构建，零 Electron / WebView 依赖，支持七大模块独立启停（关闭即零后台资源占用）与首次启动文件关联一键引导接管。

## 七大原生功能模块

| 模块 | 核心能力 | 原生底层框架 | 默认全局快捷键 |
| :--- | :--- | :--- | :--- |
| **1. 截图与贴图套件** | 区域/窗口智能吸附截图、实时色值取色、置顶穿透贴图、非破坏性矢量与马赛克标注、渐变美化、角落玻璃预览卡、离线多语种 OCR | `ScreenCaptureKit` · `Vision` · `CoreImage` | `⌥A` (区域) / `⌥W` (窗口) / `⌥O` (OCR) |
| **2. 高清录屏引擎** | 免虚拟声卡系统内录音频 + 麦克风混音、HEVC 60/120fps MP4 与 GIF 导出、录制自动隐身玻璃控制胶囊、圆形摄像头画中画、快捷键实时回显胶囊 | `ScreenCaptureKit` · `AVFoundation` · `VideoToolbox` · `ImageIO` | `⌥R` |
| **3. 剪贴板历史中心** | 自动识别并跳过 1Password / 钥匙串隐私条目（`nspasteboard.org` 规范）、SHA-256 去重、色块/缩略图预览、无焦点玻璃面板与 `CGEvent` 直接上屏粘贴 | `NSPasteboard` · `SQLite3 (WAL)` · `CryptoKit` | `⌥V` |
| **4. 原生解压缩与归档** | 免解压目录树极速预览、单文件按需提取直连内置看图/PDF、防散落智能解压、Windows GBK 中文文件名乱码修复、默认剔除 `.DS_Store` / `__MACOSX` 清净打包 | `AppleArchive` · `libarchive` (`bsdtar` / `ditto`) | Finder 双击 / 拖拽 |
| **5. 极速 HDR 看图** | Apple XDR 广色域 EDR / HDR 渲染、原生 `VisionKit` 实况文本划选与主体抠图（Subject Lifting）、前后邻图异步预加载零延迟翻页、悬浮自动隐匿玻璃胶片条与 EXIF 检视器、格式互转 | `AppKit (NSImageView HDR)` · `VisionKit` · `ImageIO` | Finder 双击 / 拖拽 |
| **6. PDF 阅读与工具箱** | 目录大纲与缩略图双栏导航、文本高亮/下划线/删除线/便签批注、页面可视化旋转重排删除、多文档合并、区间拆分、三档离线瘦身压缩、密码加密、扫描件离线 OCR | `PDFKit` · `CoreGraphics` · `Vision` | Finder 双击 / 拖拽 |
| **7. 屏幕时间与护眼休息** | 100% 本地离线活跃时长统计、键鼠闲置自动剔除、`Swift Charts` 分时段与分类看板、20-20-20 微休息与长休息双轨提醒、多显示器同步液态玻璃呼吸遮罩、录屏中自动静默免打扰 | `NSWorkspace` · `CoreGraphics` · `Swift Charts` | `⌥B` |

## 本地生成与运行 (macOS 26.0+ & Xcode 26+)

本项目使用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 管理工程文件（[project.yml](project.yml) 为唯一配置源）：

```bash
brew install xcodegen
xcodegen generate
open Prism.xcodeproj
```

也可以直接前往本仓库 [**GitHub Releases**](https://github.com/Anymoice/Prism/releases) 一键下载最新自动构建的 **`Prism.dmg`** 拖拽至 `Applications` 安装（因自用未走 Apple 付费公证，浏览器下载首次打开如提示无法验证，终端执行一次 `xattr -cr /Applications/Prism.app` 即可）。

## 技术规格文档

详见 [docs/SPEC.md](docs/SPEC.md)。
