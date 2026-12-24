# Prism（棱镜）— macOS 26+ 原生全能效率工具开发规格说明书

> **项目名称**：**Prism**（Bundle ID: `com.anymoice.Prism`）  
> **命名寓意**：棱镜（Prism）既是纯粹的光学玻璃实体（契合 macOS 26 原生 **Liquid Glass** 光学折射材质），又能将一束光折射为 **七道光谱**，对应本工具集成的 **7 大核心原生模块**。

## 1. 已确认架构与产品基线决策

1. **系统版本基线**：**仅支持 macOS 26.0 (Tahoe) 及以上**。不保留 macOS 26 以下的历史兼容层（无需 `NSVisualEffectView` 降级分支），全量直接使用 `NSGlassEffectView`、`NSGlassEffectContainerView`、SwiftUI `.glassEffect()` 与 `GlassEffectContainer`。
2. **分发与运行权限**：**不上架 Mac App Store，纯自用非沙盒全权限应用（`ENABLE_APP_SANDBOX = NO`）**。采用 XcodeGen + GitHub Actions 自动构建 Ad-hoc 签名 `Prism.app`，直接解锁 `CGEvent` 自动粘贴上屏、全局按键回显监听、任意路径免弹窗原地解压缩与系统文件关联修改。
3. **文件默认打开关联**：**内置可视化“引导接管”向导**。通过 `Info.plist` 注册完整 `CFBundleDocumentTypes`，并在首次启动向导及偏好设置中调用 `NSWorkspace.shared.setDefaultApplication(at:toOpen:)`，支持分类一键接管常见**图片、PDF 文档与压缩包**的双击默认打开方式。
4. **交付与迭代策略**：**7 大功能模块全量同步落地**（截图贴图、录屏、剪贴板、解压缩、看图、PDF 工具箱、屏幕使用时间与休息提醒），每个模块均可通过独立开关启停，后续在日常自用中持续打磨细节与修复边界 Bug。

---

## 2. 技术栈与目录结构

- **语言与构建**：Swift 6.0 + XcodeGen (`project.yml`) + GitHub Actions (`macos-26-intel`)
- **UI 与窗口体系**：AppKit (`NSStatusItem`, `NSPanel`, `NSGlassEffectView`, `NSGlassEffectContainerView`, `PDFView`, `CALayer`) + SwiftUI (`NavigationSplitView`, `.glassEffect()`, `GlassEffectContainer`, `Swift Charts`)
- **本地存储**：SQLite3 (WAL 模式) + 本地文件哈希缓存（100% 离线零云端上传）

```text
Prism/
├── project.yml                      # XcodeGen 唯一工程配置源
├── docs/SPEC.md                     # 产品与技术开发规格说明书
├── Prism/
│   ├── App/                         # AppDelegate、生命周期、文件打开路由、动态 Dock 策略
│   ├── Core/
│   │   ├── DesignSystem/            # Liquid Glass 原生组件封装 (NSGlassEffectView & SwiftUI Glass)
│   │   ├── HotKeys/                 # Carbon RegisterEventHotKey 内核级全局快捷键中心
│   │   ├── Onboarding/              # 首次启动与默认文件关联“引导接管”服务 (NSWorkspace)
│   │   ├── Permissions/             # 屏幕录制 / 辅助功能 / 输入监控 / 音视频权限按需检测与跳转
│   │   └── Storage/                 # 模块开关配置中心与 SQLite 本地持久化基础设施
│   └── Modules/
│       ├── Capture/                 # 模块 1：截图、放大镜取色、置顶贴图、矢量标注、Vision 离线 OCR
│       ├── Recorder/                # 模块 2：ScreenCaptureKit 高清内录、摄像头画中画、按键回显 HUD
│       ├── Clipboard/               # 模块 3：密码隐私过滤剪贴板监听、全文检索、玻璃快捷面板与自动粘贴
│       ├── Archive/                 # 模块 4：免解压目录树预览、防散落智能解压、GBK 乱码修复、清净压缩
│       ├── ImageViewer/             # 模块 5：ImageIO 渐进加载、EDR/HDR 画布、Live Text 实况文本、批量转换
│       ├── PDFToolkit/              # 模块 6：PDFKit 阅读批注、页面重排/合并/拆分/压缩/加密/OCR
│       └── Wellness/                # 模块 7：本地屏幕使用时间统计 (Swift Charts) 与多屏液态玻璃休息提醒
└── PrismTests/                      # 核心逻辑单元测试
```

---

## 3. 原生玻璃（Liquid Glass）实现准则

1. **AppKit 悬浮窗标准范式**：所有桌面悬浮面板（菜单栏主控面板、剪贴板快捷窗、截图角落预览卡、录屏胶囊栏、按键回显 HUD、全屏休息呼吸遮罩）均采用透明无边框 `NSPanel`（`isOpaque = false`, `backgroundColor = .clear`），将 `NSHostingView`（设置 `sizingOptions = []`）直接赋值给 `NSGlassEffectView.contentView`，再挂载至 `panel.contentView`。
2. **禁止玻璃叠玻璃（No Glass-on-Glass）**：同一浮动区域的多个玻璃按钮统一包裹在 `GlassEffectContainer` 或 `NSGlassEffectContainerView` 中共享背景折射采样。
3. **禁止父层半透明（No `opacity < 1`）**：不在玻璃视图及其父容器施加 `< 1.0` 的透明度，确保 WindowServer 120Hz 实时光学折射不退化。
4. **系统无障碍自适应**：完整遵循系统 `Reduce Transparency`、`Increase Contrast` 与 `Reduce Motion` 偏好设置。
