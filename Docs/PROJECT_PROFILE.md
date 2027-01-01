# QuickZip（快捷压缩）项目属性与 UI 落位档案

> 本文件记录 **QuickZip** 的专属身份、架构、安全红线、现有 UI 视图及对齐统一液态玻璃体系的改造映射。
> 配套统一视觉与微交互规范见同目录 [QUICK_SUITE_UI_DESIGN_SYSTEM.md](QUICK_SUITE_UI_DESIGN_SYSTEM.md)。

---

## 1. 项目基础属性

| 属性项 | 当前实测值 |
| --- | --- |
| 产品名称 / 包名 | `QuickZip` / `QuickZip.app` |
| 双语显示名 | 简体中文：**快捷压缩** · English：**QuickZip** |
| 宿主 Bundle Identifier | `com.altair.quickzip` |
| Finder 扩展 ID | `com.altair.quickzip.finder` |
| URL Scheme | `quickzip://action`、`quickzip://handoff` |
| 仓库地址 | <https://github.com/Altair-Codes/Quick-Zip> |
| 当前版本 / Build | `1.3.0` / Build `6`（见 `QuickZip.xcodeproj/project.pbxproj`） |
| 支持平台与架构 | macOS 14.0+ Universal 2（`arm64` + `x86_64`） |
| 随包静态引擎 | `libarchive 3.8.12`（BSD-2-Clause + 最小内存预算补丁）+ `xz/liblzma 5.8.5`（0BSD/PD），零 Homebrew 动态库依赖 |
| 核心技术栈 | SwiftUI + AppKit + SwiftPM `ArchiveCore`（`CLibArchive` 薄 C 桥接）+ 静态 C 引擎 |

---

## 2. 产品定位与核心能力

- **定位**：Quick 家族中的轻量、纯离线 macOS 原生归档浏览、安全解压与多格式压缩工具。
- **核心能力**：
  - **多格式浏览、包内 QuickLook 预览与拖出解压**：支持 ZIP / ZIP64（含 ZipCrypto、WinZip AES-128/256 密码及 GBK / CP437 / Shift-JIS 内联编码切换）、分卷包（`.001` / `.002` … 透明重组）、7z（普通/固实 LZMA2）、RAR4 / RAR5（未加密单卷）、TAR / TAR.GZ / TGZ / TAR.XZ / TAR.BZ2 及单文件 GZ / XZ / BZ2；选中包内文件支持 **空格 / 双击 / 右键「快速预览」** 唤起原生 `QLPreviewPanel`（图片/文本/代码/Markdown/PDF，提取至 `0700` 临时目录并自动彻底清理）；支持单选/多选文件或文件夹经原生 `NSFilePromiseProvider` 异步拖出至 Finder，底部灵动岛实时显示进度并支持失败一键重试。
  - **多格式安全创建**：支持创建 ZIP（Deflate、自动 ZIP64、UTF-8，支持 AES-256 / ZipCrypto 与系统钥匙串默认密码、10 MB–4 GB 分卷）、7z（默认单线程低内存 LZMA2）与 TAR.GZ。
  - **静默菜单栏与低内存常驻**：支持隐藏 Dock 图标常驻菜单栏；通过 AppKit `MainWindowPresenter` 管控主窗生命周期，静默动作不闪窗，关闭主窗即释放视图层级降低空载内存。

---

## 3. 工程模块架构

| 模块 / 路径 | 职责说明 |
| --- | --- |
| `ArchiveCore/CLibArchive` | 静态 `libarchive` + `liblzma` 薄 C 桥接层 |
| `ArchiveCore/Models` & `Engine` | 归档索引模型、流式浏览、单/多任务事务编排与分卷透明读取 |
| `ArchiveCore/FileIO` | 安全磁盘护栏：`mkdirat`/`openat(..., O_NOFOLLOW)`、APFS 大小写与 NFC/NFD 碰撞检测、原子无覆盖提交 |
| `ArchiveCore/Probe` | 引擎基准与矩阵探针命令行工具（实测报告见 [P0-Engine-Report.md](P0-Engine-Report.md)） |
| `QuickZipShared/` | 跨进程常量与后缀识别 `QuickZipConstants.swift`、跨应用交接协议 `QuickZipHandoff.swift`、偏好模型 `QuickZipPreferences.swift` |
| `QuickZipApp/App/` | `QuickZipApp.swift`（`AppIncomingFileRouter` + `MainWindowPresenter`）、`GlobalArchiveTaskCoordinator.swift`、`ArchivePreviewService.swift`（安全临时预览提取与 `QLPreviewPanel` 协调器）、`ArchiveDragOutService.swift`（`NSFilePromiseProvider` 拖出解压桥接与失败重试上下文）、`QuickZipActionRouter.swift`、`QuickZipSettingsStore.swift`、`QuickZipUpdateManager.swift`、`QuickZipUpdateModels.swift`、`KeychainPasswordStore.swift`、`SecurityScopedBookmarkStore.swift` |
| `QuickZipApp/State/` | `ArchiveWindowModel.swift`（单窗浏览、选区、搜索、QuickLook 预览、拖出 Promise 与工作表状态） |
| `QuickZipApp/Views/` | 17 个 SwiftUI/AppKit 视图与设计系统文件（含 `ArchiveBrowserTableView.swift` 原生表格桥接与自动生成的 `GeneratedQuickSuiteTokens.swift`，见第 5 节清单） |
| `design-tokens/` & `scripts/` | 单一事实源 `design-tokens/design-tokens.json` 与零依赖生成/对比度校验脚本 `scripts/generate_design_tokens.py` |
| `QuickZipFinder/` | App Sandbox Finder 扩展：`QuickZipFinderSyncController.swift`（隔离于 UI Token 文件） |
| `Vendor/` | 锁定版本 `versions.lock.json`、分配前内存预算补丁 `patches/01-decoder-memlimit.patch`、离线构建脚本 `scripts/build_deps.sh`、`THIRD_PARTY_LICENSES.txt` |

---

## 4. 安全底线与工程红线

1. **零 Homebrew 动态库依赖**：所有第三方压缩引擎均随包静态编译并仅链接 macOS 系统库（`zlib`、`libbz2`、`libiconv`、`CommonCrypto`），可在干净系统纯离线运行。
2. **路径逃逸与覆盖防护**：拒绝 `..`、绝对路径、盘符、NUL、符号链接、硬链接及设备特殊条目；写入一律经目录 fd `mkdirat`/`openat(..., O_NOFOLLOW)`；通过同卷独占暂存目录 `.QuickZipStaging-<UUID>`（`0700`）+ `renameatx_np(..., RENAME_EXCL)` 原子提交，重名自动顺延 `名称 (2)` 并保留 `.tar.gz` 等复合后缀。
3. **分配前内存与体积预算**：默认单任务 `256 MiB` 解码内存上限与 `32 GiB` 展开体积上限，在分配 LZMA/PPMd 字典前直接拦截炸弹归档。
4. **静默启动不闪窗**：`quickzip://` 后台动作与登录自启绝不弹出或闪烁主窗口。
5. **扩展沙盒与验证清理**：`QuickZipFinder.appex` 严格运行于 App Sandbox；测试完成后清理 `.build` 与 `DerivedData` 临时构建目录。

---

## 5. UI 架构清单与统一液态玻璃体系改造映射

### 5.1 窗口与视图清单

- **主工作台窗口（`MainWindowPresenter` 托管 `MainWindowHostView`）**：默认 `980 × 660`（最小 `880 × 580`，支持尺寸记忆 `QuickZipMainWindow`），左侧 `196pt` 导航栏（浏览多条目归档时动态展开当前归档目录树）+ 右侧内容区 + 底部状态栏与浮动任务胶囊。
- **4 大主导航分组（`MainNavSection`）**：
  1. `browser`（归档浏览）→ `ArchiveBrowserView.swift` + `ArchiveBrowserTableView.swift`（原生 `NSTableView`：空格/双击/右键 QuickLook + `NSFilePromiseProvider` 拖出解压）/ `EmptyDropView.swift`
  2. `compress`（快捷压缩）→ `CompressWorkspaceView.swift`
  3. `integration`（右键与联动）→ `IntegrationHubView.swift`
  4. `settings`（设置）→ `SettingsView.swift`
- **弹层、状态胶囊与菜单栏**：`TaskStatusCapsuleView.swift`、`MenuBarPanelView.swift`、`NewArchiveSheet.swift`、`ExtractSheet.swift`、`PasswordSheet.swift`、`AboutQuickZipView.swift`、`FileIconHelpers.swift`、`WindowLifecycleBridge.swift`、`GeneratedQuickSuiteTokens.swift`、`QuickZipDesignSystem.swift`、`MainWindowView.swift`

### 5.2 对照 [QUICK_SUITE_UI_DESIGN_SYSTEM.md](QUICK_SUITE_UI_DESIGN_SYSTEM.md) v2.0 的落地现状

| 规范维度 | v2.0 落地实现与落位文件 |
| --- | --- |
| 单一事实源 Token 与三档玻璃 / 字号 / 弹簧 | `design-tokens/design-tokens.json` → `GeneratedQuickSuiteTokens.swift`（`QuickDesignTokens`）→ `QuickZipDesignSystem.swift`：接入 `capsule / sidebar / popover` 三档玻璃、`11 / 13 / 15` 三档字号、`14 / 12 / 8 / 6 / 999` 同心圆角、`snappy / gentle / bouncy` 三档同源物理弹簧与随色板派生的 `success / warning / danger / info` 语义色 |
| 家族专属青蓝、`#F5F5F7` 画布与通透卡片体系 | 经典极简白日画布降为 `#F5F5F7`，废除系统蓝 `#007AFF` 改用家族青蓝 `#066698`（夜晚 `#4DC4F0`）；夜晚拉开 `#121418 → #1C1F26 → #252932` 两档层级；白日 `elevatedSurface` 不透明度 `82%` 叠加 `.regularMaterial`（`accessibilityReduceTransparency` 自动降级实色） |
| `48pt` 红绿灯同轴顶栏、双色相环境光与统一内容外壳 | `QuickZipApp.swift` + `MainWindowView.swift`：`ambientBackdrop` 提升双倍渐变强度并叠加密切和谐第二色相；顶栏居中标题胶囊与右侧按钮组均采用真玻璃 `capsule` 档（macOS 26 `.glassEffect` / 旧系统 `.ultraThinMaterial`）；归档浏览态与非浏览态共用固定同心 `14pt` 容器与一致边框，彻底消除切换跳变 |
| 侧栏选中态、左下角设置齿轮与反 AI 味减法 | `MainWindowView.swift` 侧栏选中态统一为 **强调色 `12%` 底 + 强调色文字 + 左侧 `3pt` 竖条**（废除整行实色填充），左下角保留 `gearshape` 入口；`EmptyDropView.swift` 拖放区常驻精致虚线描边与 `3%` 轻底纹、悬停虚线流动 + 图标弹性 bounce，**删除底部 4 个营销特性 pill**，最近记录整行可点击并把 Finder 定位收进右键菜单与 hover 浮现 |
| 全站统一表单（`96pt / 32pt`）与精确校验反馈 | `CompressWorkspaceView.swift`、`NewArchiveSheet.swift`、`ExtractSheet.swift`、`PasswordSheet.swift`：左侧标签列宽统一 `96pt`，自绘圆角文本框/路径条与弹簧分段器严格同高 `32pt`；字段校验失败精准描边变红 + 水平轻抖 1 次；密码处配克制 4 段强度指示条；分卷估算明确标注「按未压缩体积估算」 |
| 设置页真实迷你缩略图、锚点跳转与异常优先徽章 | `SettingsView.swift`：4 组自然色板 2×2 卡片升级为含迷你红绿灯顶栏、悬浮侧栏选中竖条与内容卡的**真实迷你界面缩略图**；顶部常驻 `ScrollViewReader` 快速锚点跳转条；删除全部设置卡右上角正常态状态 pill（遵循「徽章只标异常」） |
| 真玻璃弹层、实时解压路径预览、菜单栏与灵动岛升级 | `ExtractSheet` / `PasswordSheet` / `NewArchiveSheet` 升级为 `popover` 真玻璃底面，`ExtractSheet` 增加**输出目标路径实时预览**；`MenuBarPanelView` 换用 `.regularMaterial` 并补齐行 hover 与按压反馈；`TaskStatusCapsuleView` 支持完成宽度弹簧展开、失败 `4pt × 2` 轻抖与进行中进度条细微流光（均尊重 `accessibilityReduceMotion`） |

---

## 6. Quick 家族伴生联动契约

| 伴生应用 | 存在性探测与协议 | 联动行为与防重约定 |
| --- | --- | --- |
| **QuickExtensions**（`com.altair.quickextensions`） | 跨进程通知 `com.altair.quickextensions.configUpdated` + `quickzip://action` / `quickzip://handoff` 与请求队列 | 双向联动；当检测到 QuickExtensions 接管归档右键菜单时，`QuickZipFinder` 自动执行右键菜单防重，避免在 Finder 出现重复压缩/解压项 |
| **QuickNote**（`com.altair.quicknote`） | 遵循路径 + `CFBundleIdentifier`（排除 `/.Trash/`）静默探测原则 | 保持零强耦合；如未来提供「用快捷笔记打开归档内文本」等快捷能力，仅在检测到 `QuickNote.app` 时显示入口 |

---

## 7. 应用内热更新与构建验证命令

- **更新清单地址**：`https://github.com/Altair-Codes/Quick-Zip/releases/latest/download/update-manifest.json`
- **更新校验链**：GitHub HTTPS 白名单下载 Universal `.zip` → 流式 SHA-256 → Bundle ID / 版本核验 → `codesign --verify --deep --strict` → 原地原子替换（失败回滚）并自动重启。
- **常用校验、静态引擎复现与打包命令**：

```bash
# 从零复现 Universal 静态引擎（xz 5.8.5 + libarchive 3.8.12）
./Vendor/scripts/build_deps.sh --arch universal

# SwiftPM 核心测试与内存/并发消毒检查
swift test
swift test --sanitize=address
swift test --sanitize=thread

# Xcode 工程全量测试与 Release 构建
xcodebuild -project QuickZip.xcodeproj -scheme QuickZip -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath DerivedData test
xcodebuild -project QuickZip.xcodeproj -scheme QuickZip -configuration Release -derivedDataPath DerivedData build

# 本地打包并校验 Universal 通用版 DMG / ZIP / update-manifest.json
./scripts/package_macos.sh --keep-app

# 测试完成后清理临时构建缓存
rm -rf .build DerivedData
```
