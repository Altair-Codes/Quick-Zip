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
| 当前版本 / Build | `1.2.0` / Build `5`（见 `QuickZip.xcodeproj/project.pbxproj`） |
| 支持平台与架构 | macOS 14.0+ Universal 2（`arm64` + `x86_64`） |
| 随包静态引擎 | `libarchive 3.8.12`（BSD-2-Clause + 最小内存预算补丁）+ `xz/liblzma 5.8.5`（0BSD/PD），零 Homebrew 动态库依赖 |
| 核心技术栈 | SwiftUI + AppKit + SwiftPM `ArchiveCore`（`CLibArchive` 薄 C 桥接）+ 静态 C 引擎 |

---

## 2. 产品定位与核心能力

- **定位**：Quick 家族中的轻量、纯离线 macOS 原生归档浏览、安全解压与多格式压缩工具。
- **核心能力**：
  - **多格式浏览与按需解压**：支持 ZIP / ZIP64（含 ZipCrypto、WinZip AES-128/256 密码及 GBK / CP437 / Shift-JIS 内联编码切换）、分卷包（`.001` / `.002` … 透明重组）、7z（普通/固实 LZMA2）、RAR4 / RAR5（未加密单卷）、TAR / TAR.GZ / TGZ / TAR.XZ / TAR.BZ2 及单文件 GZ / XZ / BZ2。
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
| `QuickZipApp/App/` | `QuickZipApp.swift`（`AppIncomingFileRouter` + `MainWindowPresenter`）、`GlobalArchiveTaskCoordinator.swift`、`QuickZipActionRouter.swift`、`QuickZipSettingsStore.swift`、`QuickZipUpdateManager.swift`、`QuickZipUpdateModels.swift`、`KeychainPasswordStore.swift`、`SecurityScopedBookmarkStore.swift` |
| `QuickZipApp/State/` | `ArchiveWindowModel.swift`（单窗浏览、选区、搜索与工作表状态） |
| `QuickZipApp/Views/` | 15 个 SwiftUI 视图文件（见第 5 节清单） |
| `QuickZipFinder/` | App Sandbox Finder 扩展：`QuickZipFinderSyncController.swift` |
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
  1. `browser`（归档浏览）→ `ArchiveBrowserView.swift` / `EmptyDropView.swift`
  2. `compress`（快捷压缩）→ `CompressWorkspaceView.swift`
  3. `integration`（右键与联动）→ `IntegrationHubView.swift`
  4. `settings`（设置）→ `SettingsView.swift`
- **弹层、状态胶囊与菜单栏**：`TaskStatusCapsuleView.swift`、`MenuBarPanelView.swift`、`NewArchiveSheet.swift`、`ExtractSheet.swift`、`PasswordSheet.swift`、`AboutQuickZipView.swift`、`FileIconHelpers.swift`、`WindowLifecycleBridge.swift`、`QuickZipDesignSystem.swift`、`MainWindowView.swift`

### 5.2 对照 [QUICK_SUITE_UI_DESIGN_SYSTEM.md](QUICK_SUITE_UI_DESIGN_SYSTEM.md) 的现状与升级清单

| 规范维度 | 当前现状 | 对齐目标与落位文件 |
| --- | --- | --- |
| `48pt` 红绿灯同轴顶栏 | `MainWindowPresenter` 使用标准 `.titled` 窗口栏，未启用透明全高 `48pt` 顶栏与胶囊工具组 | `QuickZipApp.swift` + `MainWindowView.swift`：启用 `.fullSizeContentView` + `titlebarAppearsTransparent = true`，统一 `48pt` 顶栏（`centerY = 24pt`），右侧放置液态玻璃胶囊（含日/夜快速切换与快捷操作） |
| 应用内多层液态玻璃 + 同心圆角 | `QuickZipBentoCardModifier` 为纯色底 + `16pt` 圆角，未叠加 1px 顶部斜向高光与多层玻璃光泽 | `QuickZipDesignSystem.swift`：升级为 `14pt/12pt/8pt` 同心 `.continuous` 圆角 + 多层高光玻璃材质，完整遵守 `accessibilityReduceTransparency` 降级 |
| 白日 / 跟随系统 / 夜晚 + 4 组 AAA 自然色板 | 仅在 `MainWindowView` 有内部 `debugColorSchemeOverride`，缺少用户可控三态与 4 组自然色板 | 新增 `QuickSuiteThemeStore`（持久化 `classic` / `paper-basalt` / `moss-pine` / `glacier-tide` 与日/自动/夜三态），在 `SettingsView.swift` 增加 2×2 双预览卡片与三态弹簧分段器 |
| 弹簧分段胶囊与按钮微缩反馈 | 侧栏与压缩参数分段尚未使用可打断 `matchedGeometryEffect` 弹簧滑块，胶囊按钮无 `0.96` 弹性按压 | `MainWindowView.swift`、`CompressWorkspaceView.swift`、`QuickZipDesignSystem.swift`：统一 `.spring(duration: 0.35, bounce: 0.14)` 滑块与 `scaleEffect(isPressed ? 0.96 : 1.0)` 按钮反馈 |
| 底部灵动岛任务/状态胶囊 & 等宽数字 | `QuickZipStatusPill` 已用 `.monospacedDigit()`，底部已有任务胶囊与状态横幅 | 统一 `TaskStatusCapsuleView.swift` 与 `statusToastBanner` 为灵动岛深墨/炭墨玻璃胶囊造型与 `.spring(duration: 0.42, bounce: 0.22)` 弹性过渡（适配 `accessibilityReduceMotion`） |
| 左下角醒目设置齿轮入口 | 侧栏底栏当前点击跳转 `integration`，设置项在主导航末尾 | 侧栏最左下角固定醒目 `gearshape` 设置快捷按钮（有更新时亮起强调色圆点），右侧保留联动状态指示灯与等宽版本号 |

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
