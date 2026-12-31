# 快捷压缩（QuickZip）

轻量、免费、纯离线的 macOS 原生压缩与解压工具。拖入文件即可创建 ZIP、7z 或 TAR.GZ，打开压缩包即可浏览包内目录与按需安全解压。无账号、无订阅、无广告、无联网请求。

- **产物文件名 / Product Name**：`QuickZip.app`（`CFBundleName = QuickZip`）
- **中文显示名（`zh-Hans.lproj/InfoPlist.strings`）**：快捷压缩
- **英文显示名（`en.lproj/InfoPlist.strings`）**：`QuickZip`
- **Bundle Identifier**：`com.altair.quickzip`（Finder 扩展：`com.altair.quickzip.finder`）
- **后台与菜单栏**：支持隐藏程序坞（Dock）图标、后台静默常驻顶部菜单栏，并支持与 [快捷扩展（QuickExtensions）](https://github.com/Altair-Codes/Quick-Extensions) 双向联动与右键菜单智能防重。
- **应用内热更新**：内置 GitHub Releases `update-manifest.json` 静默检查、HTTPS 白名单下载、SHA-256 与 `codesign` 双重校验及原地原子替换自动重启（核心压缩/解压全程纯离线）。
- **系统要求**：macOS 14.0+（Universal 2 通用单包，同时支持 Apple Silicon `arm64` 与 Intel `x86_64`；macOS 26+ 启用原生 Liquid Glass，macOS 14–15 及减少透明度/高对比度自动使用不透明系统语义表面）
- **随包引擎**：静态编译锁定版 `libarchive 3.8.12` + `xz/liblzma 5.8.5`，仅链接 macOS 系统库（`zlib`、`libbz2`、`libiconv`、`CommonCrypto`），**零 Homebrew 动态库依赖**，可在干净 macOS 离线运行。

---

## 首版格式支持

| 格式 | 浏览包内目录 | 按选中项解压 | 全部解压 | 创建 |
| --- | :---: | :---: | :---: | :---: |
| ZIP / ZIP64 | 支持 | 支持 | 支持 | 支持（默认 Deflate，自动 ZIP64，UTF-8） |
| ZIP 密码（ZipCrypto / WinZip AES-128·256） | 支持 | 支持 | 支持 | 支持（AES-256 / ZipCrypto，默认密码存系统钥匙串） |
| 分卷压缩包（`.001` / `.002` …） | 支持（透明重组） | 支持 | 支持 | 支持（10 MB ~ 4 GB 预设或自定义大小） |
| 老非 UTF-8 ZIP（GBK / CP437 / Shift-JIS） | 支持（按需内联切换编码） | 支持 | 支持 | —（新包一律 UTF-8） |
| 7z（普通 / 固实 LZMA2，未加密） | 支持 | 支持 | 支持 | 支持（默认单线程低内存 LZMA2） |
| RAR4 / RAR5（未加密单卷） | 支持 | 支持 | 支持 | — |
| TAR / TAR.GZ / TGZ / TAR.XZ / TAR.BZ2 | 支持 | 支持 | 支持 | 首版创建 TAR.GZ |
| 单文件 GZ / XZ / BZ2 | 单文件视图 | — | 支持（去一层后缀输出单文件） | — |

---

## 安全与文件保护设计

1. **扩展沙盒与宿主静默直达**：内嵌 `QuickZipFinder.appex` 运行于严格 App Sandbox；宿主应用支持 Finder 右键静默读写当前目录与任意外置卷，免除重复弹窗授权。
2. **路径与句柄防护**：拒绝越界路径（`..`/绝对路径/盘符/NUL）、符号链接、硬链接及设备特殊条目；检测 APFS 语义下的大小写与 Unicode NFC/NFD 碰撞及文件-目录冲突；全程通过目录文件描述符 `mkdirat`/`openat(..., O_NOFOLLOW)` 写入。
3. **原子无覆盖提交**：同卷独占私有暂存目录（`.QuickZipStaging-<UUID>`, `0700`）+ `renameatx_np(..., RENAME_EXCL)` 提交；目标重名自动递增 `名称 (2)` 并保留 `.tar.gz` 等复合扩展名，永不覆写已有结果或损坏原文件。
4. **资源与内存预算**：默认每任务 `256 MiB` 解码内存上限与 `32 GiB` 展开体积上限（可在设置中调整，在分配 LZMA/PPMd 字典前即拦截超限归档），同时校验条目数、源文件指纹一致性及目标卷磁盘空间。

---

## 本地运行与从零构建

### 1. 直接运行本地测试制品
若工作区包含已构建的本地通用包，可直接双击或终端启动：
```bash
open Release/QuickZip.app
```
> 本地测试包采用 Ad-Hoc 临时签名与 App Sandbox；外部公开发布需另行配置 Apple Developer ID、Hardened Runtime 与 Notarization 公证。

### 2. 从零复现随包 Universal 静态引擎
```bash
# 下载校验官方锁定版 xz 5.8.5 与 libarchive 3.8.12，应用补丁并纯静态编译 Universal (arm64 + x86_64)
./Vendor/scripts/build_deps.sh --arch universal
```

### 3. 编译、测试与 Universal 通用 DMG 打包
```bash
# SwiftPM 核心测试（含 FileIO 安全边界与 ASan/TSan）
swift test
swift test --sanitize=address
swift test --sanitize=thread

# Xcode 工程 Release Universal 构建与宿主全量测试
xcodebuild -project QuickZip.xcodeproj -scheme QuickZip -configuration Release -derivedDataPath DerivedData build
xcodebuild -project QuickZip.xcodeproj -scheme QuickZip -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath DerivedData test

# 一键打包并校验单一 Universal 通用版（输出 Release/QuickZip-<version>-universal.dmg 与 Release/QuickZip.app）
./scripts/package_macos.sh --keep-app

# 测试完成后清理临时构建缓存
rm -rf .build DerivedData
```

---

## 仓库目录结构

- `QuickZipApp/`：SwiftUI + AppKit 主应用源码、双语 `xcstrings`、沙盒权限、`Info.plist` 与图标资源
- `ArchiveCore/`：`CLibArchive` 薄 C 桥接、`Models/`、`FileIO/` 安全磁盘护栏、`Engine/` 事务引擎、`Probe/` 命令行探针
- `Vendor/`：`versions.lock.json`、分配前内存预算补丁 `patches/`、离线构建脚本 `scripts/` 与 `THIRD_PARTY_LICENSES.txt`
- `QuickZipTests/`：轻量无敏感数据夹具、`FileIOTests/`、`ArchiveCoreTests/`、`QuickZipAppTests/` 与自动化验收脚本
- `Docs/`：[P0-Engine-Report.md](Docs/P0-Engine-Report.md) 与 [P3-Release-Verification.md](Docs/P3-Release-Verification.md)

---

## 第三方许可

完整许可文本随包内置于应用「关于快捷压缩 → 第三方开源许可」及 [Vendor/THIRD_PARTY_LICENSES.txt](Vendor/THIRD_PARTY_LICENSES.txt)：
- **libarchive 3.8.12**：BSD-2-Clause License（含可审计最小补丁 `Vendor/patches/01-decoder-memlimit.patch`）
- **XZ Utils / liblzma 5.8.5**：0BSD / Public Domain
