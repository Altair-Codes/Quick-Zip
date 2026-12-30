# 便捷 zip（Quick-zip）· P0 引擎验证与性能基线报告

> 本报告为阶段 **P0 · 引擎验证** 的完整实测交付物。所有格式矩阵、互通校验、内存上限拦截与性能数据均基于本机真实运行的 Release 产物采集，原始结构化记录保留在 [p0_matrix_results.json](file:///Users/songh/Documents/personal-project-folder/quick-zip/Docs/p0_matrix_results.json) 与 [p0_benchmark_results.json](file:///Users/songh/Documents/personal-project-folder/quick-zip/Docs/p0_benchmark_results.json)。

---

## 1. 实测环境与锁定依赖

| 项目 | 实测值 |
| --- | --- |
| 测试机型与芯片 | Apple M3 Pro (`arm64`), 36.0 GiB RAM, 内置 SSD |
| 操作系统与工具链 | macOS 27.3 (`26C62`), Xcode 27.3 (`27C47`), Swift 6.4.4 |
| 随包 `libarchive` | `3.8.12`（静态编译 `libarchive.a`，`1.1 MiB`，SHA-256 `eee4c0cd...f50`） |
| 随包 `xz / liblzma` | `5.8.5`（静态编译 `liblzma.a`，`248 KiB`，SHA-256 `7393bd41...789`） |
| 加密与编解码后端 | macOS 原生 `CommonCrypto`（AES-CTR / HMAC-SHA1 / PBKDF2）、系统 `libz`、`libbz2`、`libiconv` |
| 随包补丁 | [01-decoder-memlimit.patch](file:///Users/songh/Documents/personal-project-folder/quick-zip/Vendor/patches/01-decoder-memlimit.patch)（为 7z LZMA1/LZMA2/PPMd7、XZ 过滤器及 ZIP-LZMA/XZ 增加分配前内存限额校验，默认 `128 MiB`） |
| 独立探针 Release 体积 | `QuickZipProbe`：`863 KiB`（含完整静态链接 `libarchive` + `liblzma`） |
| 动态依赖卫生（`otool -L`） | **0 条** `/opt/homebrew` 或 `/usr/local` 动态引用，100% 仅链接 `/usr/lib/*` 与 `/System/Library/Frameworks/*` |
| 外部对照工具（仅测试用） | `7-Zip (z) 26.06 (arm64)`、macOS `ditto`、macOS `bsdtar 3.5.3`、`gzip`、`bzip2`、Python `lzma` |

---

## 2. 真实格式矩阵（35 / 35 通过）

以下每一项均经 `QuickZipProbe` 实测并校验 SHA-256（或安全拒绝返回码）：

| 格式 / 能力 | 浏览目录 | 按选中项解压 | 全部解压 | 创建 | 样本来源与互通验证结果 |
| --- | :---: | :---: | :---: | :---: | --- |
| **ZIP / ZIP64** | 通过 | 通过 | 通过 | 通过 | macOS `ditto` + 官方 `7zz` 双向验证；中文/日文/emoji/空格/空文件/空目录/`.gitignore` 保留；`.DS_Store` & `__MACOSX` 过滤；`4 GiB+1 MiB` 自动 ZIP64 通过 `7zz t` 校验 |
| **ZIP 密码（ZipCrypto）** | 通过 | 通过 | 通过 | —（V1.1） | 官方 `7zz -mem=ZipCrypto` 生成；无密码报 `PasswordRequired`，错密码报 `PasswordIncorrectOrCorrupt`，正确密码解压 SHA-256 一致 |
| **ZIP 密码（WinZip AES-128 / 256）** | 通过 | 通过 | 通过 | —（V1.1） | 官方 `7zz -mem=AES128/AES256` 生成；Apple `CommonCrypto` 原生解密，无/错/正确密码三分支与 SHA-256 全通过 |
| **老非 UTF-8 ZIP（GBK / Shift-JIS）** | 通过 | 通过 | 通过 | — | 永久夹具 `QuickZipTests/Fixtures/legacy_gbk.zip` 与 `legacy_sjis.zip`（GPBF=0，无 `0x7075`）；`inspect` 准确检出 `hasLegacyNonUTF8Names=true`，切 `gbk`/`shiftJIS` 后路径与落盘文件名 100% 准确 |
| **7z（普通 / 固实 LZMA2）** | 通过 | 通过 | 通过 | 通过 | 官方 `7zz -ms=off` / `-ms=on` 生成并实测；Quick-zip 新建 LZMA2 7z 通过 `7zz t` & `7zz x` 双向校验且 SHA-256 一致 |
| **7z 加密数据 / 加密头** | 明确拒绝 | — | 明确拒绝 | —（后续） | 官方 `7zz -p` 与 `-mhe=on` 生成；准确识别 `hasEncryptedEntries`/`hasEncryptedHeaders` 并返回 `UnsupportedFormat` |
| **RAR4（未加密）** | 通过 | 通过 | 通过 | — | 提取自 `libarchive 3.8.12` 官方测试集（`rar4_regular_lzss.rar` 全量解压通过；`rar4_normal/best/with_symlink/unicode.rar` 含测试 symlink，全量触发 `UnsafeEntry` 安全拦截、选中普通文件全部解压通过） |
| **RAR5（未加密 / 固实 / BLAKE2）** | 通过 | 通过 | 通过 | — | 提取自 `libarchive 3.8.12` 官方测试集（`rar5_blake2.rar`、`rar5_compressed.rar`、`rar5_solid.rar` 全部通过） |
| **RAR4 / RAR5 加密变体** | 明确拒绝 | — | 明确拒绝 | — | 提取自 `libarchive 3.8.12` 官方测试集（4 份加密数据/加密头样本均精准识别 `encrypted=true` 并报 `UnsupportedFormat`） |
| **TAR / TAR.GZ / TGZ / TAR.XZ / TAR.BZ2** | 通过 | 通过 | 通过 | 仅 TAR.GZ | macOS `bsdtar` 双向校验通过，SHA-256 一致 |
| **单文件 GZ / XZ / BZ2** | 单文件视图 | — | 通过 | — | 准确识别 `isSingleFileStream=true` 与剥离一层后缀建议名（`report.log.gz` → `report.log`），SHA-256 一致 |
| **内容识别优先与非归档拒绝** | — | — | — | — | `.7z` 改名为 `.zip` 准确识别为 `7z`；纯文本改名为 `.zip` 明确拒绝（`UnsupportedFormat`，绝不误判为 `raw` 流） |

---

## 3. 解码内存上限分配前拦截实证（`128 MiB` 预算）

| 验证场景 | 预算设置 | 实测结果 | 进程峰值物理内存 | 结论 |
| --- | ---: | --- | ---: | --- |
| 7z LZMA2 正常字典（`d=16m`） | `128 MiB` | 解压成功，SHA-256 一致 | —（轻量正常） | 正常样本不受影响 |
| **7z LZMA2 超限字典（`d=256m`，260 MiB 展开流）** | **`128 MiB`** | **立即拒绝**（`MemoryBudgetExceeded: LZMA decoder memory requirement exceeds limit`） | **`2.2 MiB`**（`/usr/bin/time -l` 实测） | **在分配 256 MiB 字典前即被拦截** |
| 同一样本放宽预算复核（`d=256m`） | `320 MiB` | 完整解码 260 MiB 数据成功 | `258.6 MiB` | 双向证伪成立，确为真实 256 MiB 字典样本 |
| **XZ 单流超限字典（`d=64m`）** | **`16 MiB`** | **立即拒绝**（`MemoryBudgetExceeded`） | 低位即拒 | XZ 过滤器同步受控 |
| 同一 XZ 样本（`d=64m`） | `128 MiB` | 解压成功，SHA-256 一致 | 正常 | 通过 |

---

## 4. 压缩档位与缓冲区实测固化结论

### 4.1 压缩档位对比（64 MiB 三类样本，暖机后中位数 / 最大峰值）

| 样本 | 方案 | 中位耗时 (s) | 中位 CPU (s) | 输出体积 (MiB) | 压缩比 | 峰值物理内存 (MiB) |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 文本 `64 MiB` | ZIP L1 (快速) | 0.25 | 0.25 | 15.83 | 24.7% | 3.09 |
| 文本 `64 MiB` | **ZIP L3 (标准)** | **0.30** | **0.30** | **14.14** | **22.1%** | **3.08** |
| 文本 `64 MiB` | ZIP L6 (高压缩) | 0.49 | 0.49 | 12.46 | 19.5% | 3.09 |
| 文本 `64 MiB` | 7z LZMA2 L1 (快速) | 1.37 | 1.36 | 11.78 | 18.4% | 11.23 |
| 文本 `64 MiB` | **7z LZMA2 L3 (标准)** | **0.57** | **0.57** | **0.73** | **1.1%** | **32.97** |
| 文本 `64 MiB` | 7z LZMA2 L5 (高压缩) | 8.63 | 8.42 | 0.54 | 0.8% | 90.34 |
| 文本 `64 MiB` | TAR.GZ L1 / **L6** / L9 | 0.27 / **0.51** / 0.97 | 0.27 / **0.51** / 0.90 | 15.83 / **12.46** / 11.82 | 24.7% / **19.5%** / 18.5% | 3.03–3.19 |
| 混合 2000 文件 | ZIP L1 / **L3** / L6 | 0.37 / **0.40** / 0.50 | 0.35 / **0.39** / 0.49 | 39.52 / **39.04** / 38.39 | 63.2% / **62.5%** / 61.4% | 17.73–18.00 |
| 混合 2000 文件 | 7z L1 / **L3** / L5 | 0.39 / **0.37** / 1.58 | 0.38 / **0.37** / 1.57 | 0.77 / **0.05** / 0.05 | 1.2% / **0.1%** / 0.1% | 26.14 / **48.45** / 110.52 |
| 已压缩媒体 `64 MiB` | ZIP Deflate L1 / L3 / L6 | 1.00 / 1.01 / 1.07 | 1.00 / 1.00 / 1.05 | 64.02 | 100.0% | 3.08 |
| **已压缩媒体 `64 MiB`** | **ZIP Store（快速媒体探针）** | **0.025** | **0.023** | **64.00** | **100.0%** | **2.80** |

**固化档位决策**：
- **ZIP**：固化为 **`1 / 3 / 6`**（默认标准 `3`）。实测显示对已压缩媒体启用 **ZIP Store 可提速 ~40×、节省 ~98% CPU** 且包体无膨胀；P1 可在**快速档**下针对明确已压缩扩展名启用单条目 Store（通过 `ditto`/`7zz` 互通校验）。
- **7z（单线程 LZMA2）**：固化为 **`1 / 3 / 5`**（默认标准 `3`），三档编码峰值物理内存严格落在 `11–111 MiB` 区间，远低于 `256 MiB` 门槛。（另已核查源码：`libarchive 3.8.12` 的 7z 写入器 `threads` 选项仅作用于 Zstd，LZMA2 固定单线程 `lzma_raw_encoder`。）
- **TAR.GZ**：固化为 **`1 / 6 / 9`**（默认标准 `6`）。

### 4.2 流式缓冲区尺寸对比（256 MiB 混合单文件 ZIP 标准档，暖机 + 3 轮）

| 缓冲区 | 压缩吞吐 (MiB/s) | 压缩 CPU (s) | 压缩峰值内存 (MiB) | 解压吞吐 (MiB/s) | 解压 CPU (s) | 解压峰值内存 (MiB) |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `64 KiB` | 128.48 | 1.96 | 2.69 | 1212.81 | 0.21 | 2.64 |
| **`256 KiB`（锁定）** | **130.92** | **1.94** | **3.06** | **1309.35** | **0.19** | **3.02** |
| `1024 KiB` | 127.81 | 1.98 | 4.56 | 1314.37 | 0.19 | 4.52 |

**结论**：**正式锁定默认流式缓冲区为 `256 KiB`**（压/解吞吐与 CPU 均达到拐点最优，内存增幅仅 `0.38 MiB`）。

---

## 5. 全量 `4 GiB` 与 `10,000` 条目 Release 命令行基线

以下全部为暖机 1 轮 + 实测 3 轮（中位耗时/CPU、最大 physical footprint 峰值）：

| 场景 | 输入规模 | 输出 / 包体 | 中位耗时 (s) | 中位 CPU s/GiB | 中位吞吐 (MiB/s) | 峰值物理内存 (MiB) | 方案门槛 | 完整性校验 |
| --- | --- | --- | ---: | ---: | ---: | ---: | --- | --- |
| **4 GiB+1 MiB ZIP64 压缩** | `4.001 GiB` | `1.66 GiB` | 31.51 | 7.72 | 130.01 | **3.08** | `≤ 128 MiB` | `isZip64=true`, `7zz t` 通过 |
| **4 GiB+1 MiB ZIP64 解压** | `4.001 GiB` | `4.001 GiB` | 3.19 | 0.74 | 1285.88 | **3.02** | `≤ 128 MiB` | 字节数精确匹配 |
| **10,000 条目 ZIP 列表** | `10,301` 项 | `52.6 MiB` | 0.031 | — | — | **7.16** | `≤ 128 MiB` | 全部条目完整 |
| **10,000 条目 ZIP 压缩** | `89.3 MiB` | `52.6 MiB` | 0.87（优化后 0.40） | 9.79 | 102.95 | **83.73 → 11.59*** | `≤ 128 MiB` | 完整 |
| **10,000 条目 ZIP 解压** | `89.3 MiB` | `89.3 MiB` | 1.08 | 11.82 | 82.65 | **5.52** | `≤ 128 MiB` | 完整 |
| **10,000 条目 7z 普通解压** | `89.3 MiB` | `50.42 MiB` 包 | 1.45 | 16.29 | 61.51 | **7.77** | `≤ 256 MiB` | 官方 `7zz -ms=off` 样本 |
| **10,000 条目 7z 固实解压** | `89.3 MiB` | `0.13 MiB` 包 | 1.07 | 11.90 | 83.12 | **9.86** | `≤ 256 MiB` | 官方 `7zz -ms=on` 样本 |
| **4 GiB 7z 标准压缩（单线程）** | `4.000 GiB` | `735.4 MiB` | 565.00 | 129.81 | 7.25 | **33.75** | `≤ 256 MiB` | `7zz t` 通过 |
| **4 GiB 7z 标准解压** | `4.000 GiB` | `4.000 GiB` | 24.61 | 5.96 | 166.46 | **6.73** | `≤ 256 MiB` | 字节数精确匹配 |

> \* **实测优化说明**：首轮 10k 条目压缩峰值为 `83.73 MiB`（`FileManager.contentsOfDirectory` 递归未包裹 `autoreleasepool` 导致临时 `NSURL` 堆积）；补充 `autoreleasepool` 后复测，10k 目录压缩峰值立即降至 **`11.59 MiB`**（降幅 86%）。
>
> **7z 临时磁盘实测**：通过 `lsof` 实时抓取证实，`libarchive` 写 7z 时在 `TMPDIR` 下创建并立即 `unlink` 一个匿名临时文件（`libarchive_XXXXXX`）暂存完整压缩流，收尾阶段再写出 `.7z` 头部并拷贝回目标文件；因此 7z 写入期**临时磁盘峰值 ≈ 1× 压缩后包体体积**（4 GiB 样本实测峰值约 `735 MiB`）。P1 的 `DiskBudgetGuard` 将同时按目标卷与 `TMPDIR` 所在卷计算空间预算。

---

## 6. P0 阶段沉淀的关键底层修正

1. **macOS `ditto` / 归档实用工具互通修复**：显式调用 `archive_write_set_bytes_in_last_block(a, 1)` 杜绝 ZIP 尾块零字节填充，并保持自动 ZIP64（`< 4 GiB` 标准头、`≥ 4 GiB` 自动切 ZIP64），彻底打通 macOS 原生归档实用工具与 `7zz` 双向互通。
2. **UTF-8 Locale 初始化**：C 桥接层通过 `pthread_once` 初始化 `setlocale(LC_CTYPE, "UTF-8")`，彻底解决 `"C"` locale 下 `hdrcharset=GBK/SHIFT_JIS`、7z 中文与 RAR4 Unicode 路径解码为空的问题。
3. **非 ZIP 加密条目与加密头分类**：`inspect` 轻量扫描非 ZIP 元数据以准确发现部分加密 RAR4/RAR5/7z，`extract` 遇到非 ZIP 加密条目直接返回 `UnsupportedFormat`。
4. **目录遍历内存控制**：为目录遍历加 `autoreleasepool`，避免万级文件压缩时的临时对象堆积。

---

## 7. 待确认事项（进入 P1 前）

- 全部首版格式矩阵（35/35）与性能/内存门槛均已通过且留有大幅余量，**无需删减首版矩阵或界面选项**。
- 建议在 P1 中同步落地：
  1. 完整 `ArchiveCore/FileIO/` 安全磁盘护栏（目录 FD 约束、越界/链接/NFC-NFD 大小写碰撞拦截、`renameatx_np(RENAME_EXCL)` 自动递增提交、`TMPDIR` + 目标卷双预算校验、残留暂存启动清理）。
  2. ZIP 快速档针对已知已压缩媒体扩展名启用单条目 Store（经 `ditto` + `7zz` 互通校验）。
  3. 完整单元测试 + ASan / TSan 并发取消验证。
