# 便捷 zip（Quick-zip）· P3 发版候选验收报告

> 本报告记录发版候选制品 `Release/Quick-zip.app`（`v1.0.0`，Bundle ID `com.altair.quickzip`）的全部实测结果，原始 JSON 采样文件均保存在 `Docs/p3_*.json`。

---

## 1. 测试环境与发版候选制品核验

| 项目 | 实测结果 | 门槛 / 要求 | 状态 |
| --- | --- | --- | :---: |
| 测试设备与系统 | Apple M3 Pro (`arm64`) / 36.0 GiB RAM / 内置 SSD / macOS 27.3 (`26C62`) / 120 Hz ProMotion（帧测锁 60 Hz） | 如实记录设备与系统版本 | 已记录 |
| 工具链与部署目标 | Xcode 27.3 (`27C47`), Swift 6.4.4, SDK macOS 27.3, Deployment Target macOS 14.0+ | macOS 14+，macOS 26+ 启用 Liquid Glass | 通过 |
| 随包引擎版本 | `libarchive 3.8.12` + `liblzma 5.8.5`（含 `Vendor/patches/01-decoder-memlimit.patch`） | 锁定版本静态随包 | 通过 |
| 本地测试制品 | `Release/Quick-zip.app`（`arm64` Release） | 可启动本地测试 `.app` | 通过 |
| `.app` 逻辑体积 | **`1.90 MiB`**（1,994,073 bytes，常规文件之和） | `≤ 20 MiB` | **通过** |
| 动态库卫生（`otool -L`） | **0 条** `/opt/homebrew` 或 `/usr/local` 依赖，仅链接系统库 | 无 Homebrew 干净机器可离线运行 | **通过** |
| 代码签名与沙盒权限 | 本地 Ad-Hoc 签名通过 `codesign --verify --deep --strict`；启用 App Sandbox（`app-sandbox`、`user-selected.read-write`、`bookmarks.app-scope`） | 本地开发/临时签名；外部公证另行执行 | **通过** |
| 双语与文档类型 | `zh-Hans` →「便捷 zip」、`en` → `Quick-zip`；声明 ZIP / 7z / RAR / TAR / 单文件 GZ·XZ·BZ2；内置 `THIRD_PARTY_LICENSES.txt` | 双语本地化、Finder 打开方式与许可随包 | **通过** |

---

## 2. 性能与资源回收实测汇总

### 2.1 空闲占用（[p3_idle_results.json](file:///Users/songh/Documents/personal-project-folder/quick-zip/Docs/p3_idle_results.json)）

| 场景 | 实测物理内存 | 实测平均 CPU（单核 100%） | 方案门槛 | 结论 |
| --- | ---: | ---: | --- | :---: |
| 空窗冷启动静置 30s 后无干扰采样 60s | **`48.0 → 47.0 MiB`** | **`0.033%`** | `≤ 64 MiB`，CPU `≤ 0.5%` | **通过** |
| 打开 200 文件归档 → 关闭会话 → 最小化并恢复后静置 15s 再采 15s | **`61.11 MiB`**（开包期 `52.59 MiB`，FD=`5`） | **`0.017%`** | `≤ 64 MiB`，无持续渲染 | **通过** |

> 注：首轮测试曾每 5 秒外部调用 `/usr/bin/footprint --pid`，引入 `0.64%` 观察者 attach CPU 噪声；修正为 60s 窗口首尾采样后测得真实空闲 CPU 为 `0.033%`。

### 2.2 应用态 `4 GiB` 与 `10,000` 条目全量负载（[p3_perf_results.json](file:///Users/songh/Documents/personal-project-folder/quick-zip/Docs/p3_perf_results.json)）

以下全部在真实沙盒 `Release/Quick-zip.app` 进程内经由 `GlobalArchiveTaskCoordinator` + 完整 `FileIO` 安全暂存/原子提交 + 实时 5 Hz 状态胶囊驱动执行：

| 场景 | 轮次 | 中位耗时 (s) | 中位 CPU s/GiB | 中位吞吐 (MiB/s) | 最大峰值物理内存 | 方案门槛 | 结论 |
| --- | :---: | ---: | ---: | ---: | ---: | --- | :---: |
| **`4 GiB+1 MiB` ZIP64 标准压缩** | 暖机+3 | 22.67 | 5.79 | 180.68 | **`66.78 MiB`** | `≤ 128 MiB` | **通过** |
| **`4 GiB+1 MiB` ZIP64 标准解压** | 暖机+3 | 2.11 | 0.49 | 1940.88 | **`62.52 MiB`** | `≤ 128 MiB` | **通过** |
| **`10,000` 条目混合目录 ZIP 压缩** | 暖机+3 | 1.02 | 12.25 | 87.95 | **`57.50 MiB`** | `≤ 128 MiB` | **通过** |
| **`10,000` 条目混合目录 ZIP 解压** | 暖机+3 | 1.92 | 22.43 | 46.54 | **`57.50 MiB`** | `≤ 128 MiB` | **通过** |
| **`4 GiB` 7z 标准单线程压缩** | 1 轮 | 222.17 | 49.32 | 18.44 | **`94.77 MiB`** | `≤ 256 MiB` | **通过** |
| **`4 GiB` 7z 标准解压** | 暖机+3 | 4.88 | 1.22 | 838.61 | **`91.55 MiB`** | `≤ 256 MiB` | **通过** |

> 对比 P0 命令行基线（[P0-Engine-Report.md](file:///Users/songh/Documents/personal-project-folder/quick-zip/Docs/P0-Engine-Report.md)）：
> - 在 `4 GiB` 大文件流式读写中，接入 UI 与 5 Hz 进度胶囊未引入可观测 CPU 开销（且 Swift 生成的结构化文本流较 P0 Python blake2b 文本更易压缩，吞吐更高）；
> - 在 `10,000` 条目混合目录场景中，相比 P0 原始探针（不含安全检查），P3 全量启用了每文件 `SourceFingerprint`、APFS NFC/NFD 碰撞追踪、`DirFDWriter` 逐级 `O_NOFOLLOW` 打开及 `futimens` 安全时间戳回写，峰值物理内存仅 `57.50 MiB`（比 P0 初始 `83.73 MiB` 更低）。

### 2.3 GPU 与交互流畅度（[p3_hitch_results.json](file:///Users/songh/Documents/personal-project-folder/quick-zip/Docs/p3_hitch_results.json)）

| 观测维度 | 实测结果 | 备注与状态 |
| --- | --- | --- |
| 优化前全窗重绘诊断 | 78 次 hitch（`213.5 ms/s`） | 已定位为 `MainWindowView` 直接读取 5 Hz `activeTask` 触发全表重算 |
| **优化后 60 Hz 连续滚动（后台 ZIP 高压缩 + 5 Hz 状态胶囊）** | 518 帧滚动中主线程最慢单帧执行 **`9.85 ms`**（`< 16.67 ms`），滚动阶段 hitch 降至 `2–5` 次（`8.56–19.44 ms/s`） | 通过拆分 `EngineBusyState` 与后台预格式化 `sizeText`/`modifiedText` 大幅收敛 |
| 全段（含 2,000 行 `Table` 瞬间搜索替换 + 首次弹出 `NewArchiveSheet`） | 11 秒共 15 次 hitch，瞬时峰值 `432.55 ms`（均值 `128.22 ms/s`） | **未达 `< 5 ms/s` 理想线**；根因已定位于 SwiftUI `Table` 对 2,000 行全量替换 diff 与首次 Sheet 实例化，属后续性能迭代项（非发版阻断项） |
| `xctrace Animation Hitches` / `Metal System Trace` | 本机 `DevToolsSecurity -status` 返回 `Developer mode is currently disabled`，无交互终端无法弹管理员授权框 | 需用户在开启 Developer Mode 后于 Xcode Instruments 附着复测 |

### 2.4 两批次 30 轮进程级泄漏与资源回收复测（[p3_leak30_results.json](file:///Users/songh/Documents/personal-project-folder/quick-zip/Docs/p3_leak30_results.json)）

在同一常驻 `Release/Quick-zip.app` 进程内，先暖机 3 轮并静置 30 秒，再执行 **2 批次 × 30 轮**（共 63 轮）全流程混合操作（ZIP/7z/TAR.GZ 创建、开包浏览、搜索、关包、解压、中途取消、损坏截断包失败），每批次于第 10 / 20 / 30 轮回到空窗静置 30 秒取样，退出时执行 `/usr/bin/leaks --atExit`：

| 检查点 | 物理内存（含 `leaks` 堆日志基线） | 相对暖机基线净增量 | 打开文件描述符（FD） | 方案门槛 | 结论 |
| --- | ---: | ---: | ---: | --- | :---: |
| 暖机 3 轮 + 静置 30s 基线 | `129.52 MiB` | `0.00 MiB` | `10` | 基线 | — |
| Batch 1 · 第 10 轮（静置 30s） | `131.72 MiB` | **`+2.20 MiB`** | `10` | `≤ 8 MiB`，FD 不涨 | **通过** |
| Batch 1 · 第 20 轮（静置 30s） | `132.80 MiB` | **`+3.28 MiB`** | `10` | `≤ 8 MiB`，FD 不涨 | **通过** |
| Batch 1 · 第 30 轮（静置 30s） | `133.34 MiB` | **`+3.83 MiB`** | `10` | `≤ 8 MiB`，FD 不涨 | **通过** |
| Batch 2 · 第 10 轮（静置 30s） | `131.91 MiB` | **`+2.39 MiB`** | `10` | 回落无累积上涨 | **通过** |
| Batch 2 · 第 20 轮（静置 30s） | `132.97 MiB` | **`+3.45 MiB`** | `10` | `≤ 8 MiB`，FD 不涨 | **通过** |
| Batch 2 · 第 30 轮（静置 30s） | `134.86 MiB` | **`+5.34 MiB`** | `10` | `≤ 8 MiB`，FD 不涨 | **通过** |
| **`/usr/bin/leaks --atExit` 扫描** | — | **`0 leaks / 0 bytes`** | — | **Leaks = `0`** | **通过** |

---

## 3. 全套自动化回归测试汇总

- **P0 格式矩阵（`run_p0_matrix.py`）**：`35 / 35` 通过（ZIP/ZIP64、ZipCrypto & WinZip AES-128/256、老 GBK/Shift-JIS ZIP、7z 普通/固实、RAR4/RAR5、TAR 全系、单文件 GZ/XZ/BZ2、128 MiB 解码内存分配前拦截）。
- **P1 单元测试（`swift test`）**：`20 / 20` 通过；**ASan** `20 / 20` 通过；**TSan** `20 / 20` 通过；引擎 30 轮 `leaks` `0 leaks`。
- **P2/P3 Xcode 沙盒宿主测试（`xcodebuild test`）**：`23 / 23` 通过（`FileIOTests` 8 + `P0ProbeTests` 1 + `P1EngineIntegrationTests` 11 + `QuickZipAppTests` 3）。

---

## 4. 留待人工现场复核项（本机无法完全自动替代的交互项）

1. **Finder 与系统入口**：右键真实 `.zip`/`.7z`/`.rar`/`.tar.gz`/`.gz` 文件选择「打开方式 → 便捷 zip」，并验证拖放至 Dock 图标、中文/英文系统语言切换下的菜单栏与 Dock 显示名。
2. **辅助功能与多系统版本**：在「系统设置 → 辅助功能 → 显示」中分别开启「减少透明度」「提高对比度」「减少动态效果」及 VoiceOver 完整键盘导航走查；如有 macOS 14–15 及 Intel 机器，另行补充兼容外观与 Universal 2 构建复核。
3. **Xcode Instruments 深度图形采证**：在开启 Developer Mode 后使用 Instruments `Animation Hitches` 与 `Metal System Trace` 对比普通材质与 Liquid Glass。
4. **公证发布（后续对外分发时单独执行）**：配置正式 Apple Developer ID 证书、开启 Hardened Runtime、`notarytool` 公证与 `stapler` 装订，并在干净 macOS 机器验证 Gatekeeper。

---

## 5. 发版候选结论

- **发版阻断项核查**：确认内存泄漏 = `0`、持续资源/FD 增长 = `0`、归档写入/互通错误 = `0`、安全路径与覆盖防护全通过。
- **综合判定**：**满足本地发版候选验收标准**，可交付 `Release/Quick-zip.app` 进行手工交互复核与试用。
