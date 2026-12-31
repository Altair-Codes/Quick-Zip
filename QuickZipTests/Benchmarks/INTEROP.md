# 互操作测试样本与验证说明（INTEROP）

本目录及 `QuickZipTests/Fixtures/` 中的测试样本均不含任何个人或敏感信息，用于端到端互通回归与格式矩阵复核。

## 1. 永久轻量化样本夹具

| 样本路径 | 格式与特性 | 来源与构造方式 | 验收目的 |
| --- | --- | --- | --- |
| `QuickZipTests/Fixtures/legacy_gbk.zip` | 无 UTF-8 标记（GPBF=0）、无 `0x7075` 扩展的 GBK 中文 ZIP | `run_p0_matrix.py` 按 PKZIP 规范构造（含 `财务报表/2026年度汇总.txt`） | 校验 `hasLegacyNonUTF8Names` 自动探测及切 GBK 后列表与落盘一致 |
| `QuickZipTests/Fixtures/legacy_sjis.zip` | 无 UTF-8 标记的 Shift-JIS 日文 ZIP | `run_p0_matrix.py` 按 PKZIP 规范构造（含 `資料/設計メモ.txt`） | 校验 Shift-JIS 编码切换及日文文件名无损提取 |
| `QuickZipTests/Fixtures/rar/*.rar`（12 份） | RAR4 常规/压缩/Unicode/含软链/加密数据/加密头；RAR5 BLAKE2/压缩/固实/加密数据/加密头 | `Vendor/scripts/extract_rar_fixtures.py` 从官方 `libarchive-3.8.12/libarchive/test/*.uu` 确定性解码（详见 `QuickZipTests/Fixtures/rar/SOURCES.md`） | 校验 RAR4/RAR5 浏览、安全软链拦截、选择性提取与加密变体清晰拒绝 |

## 2. 运行期动态生成的互通对照样本（测后自动删除）

- **macOS 归档实用工具等价工具（`ditto -c -k` / `ditto -x -k`）**：验证 Quick-zip 生成的 ZIP（含快速档媒体 Store + 文本 Deflate 混合包、UTF-8 多语种与 emoji、空文件、空目录、`.gitignore` 保留与 `.DS_Store`/`__MACOSX` 过滤）在 macOS 原生归档实用工具下无报错解开且 SHA-256 一致。
- **官方 `7-Zip (z) 26.06 (arm64)`（仅测试对照，不被 App 链接）**：
  - 生成 ZipCrypto、WinZip AES-128、WinZip AES-256 加密 ZIP，验证无密码 / 错密码 / 正确密码三分支及 SHA-256 一致；
  - 生成普通（`-ms=off`）与固实（`-ms=on`）LZMA2 7z、加密数据与加密头 7z、以及真实 `256 MiB` 字典 7z，验证浏览、局部目录解压、加密拒绝与 `128 MiB` 分配前内存预算拦截；
  - 使用 `7zz t` 与 `7zz x` 双向校验 Quick-zip 创建的 `4 GiB+1 MiB` 自动 ZIP64、`4 GiB` 7z 与常规 7z 完整性。
- **macOS `bsdtar 3.5.3` / `gzip` / `bzip2` / Python `lzma`**：双向验证 TAR / TAR.GZ / TGZ / TAR.XZ / TAR.BZ2 及单文件 GZ / XZ / BZ2 解压与去一层后缀建议名。

## 3. 自动化复现命令

```bash
# P0 格式矩阵（35/35）
swift build -c release --product QuickZipProbe
python3 QuickZipTests/Benchmarks/run_p0_matrix.py

# P1 安全边界与 ASan / TSan
swift test
swift test --sanitize=address
swift test --sanitize=thread

# P3 发版候选完整验收（按需分阶段执行）
python3 QuickZipTests/Benchmarks/run_p3_verification.py idle
python3 QuickZipTests/Benchmarks/run_p3_verification.py perf
python3 QuickZipTests/Benchmarks/run_p3_verification.py hitch
python3 QuickZipTests/Benchmarks/run_p3_verification.py leak30
```
