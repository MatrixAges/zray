# 独立待办计划：`std:json` + `std:url` 全量纯 ZX 自举（`FS-1` 轨 1/2）与标准库源码目录按需压缩

> **对应任务**：[todos_self_hosted.md](../../todos_self_hosted.md) `FS-1`（轨 1：`std:json`；轨 2：`std:url` 含 Unicode 18.0.0 IDNA/NFC/Punycode/IPv4/IPv6/FileURL）
> **固定引导器**：`.zig-cache/verification-tmp/w495-stage3/bin/zxc-bootstrap`（`12.92 MB`，本波无需升级 `stage0`，但需编出并验证阶段产物 `bin <= 13.00 MB`、`wall <= 12.00s`、`max_rss <= 1200 MB`）
> **严格门槛**：`--wave-gate`（生产 `.rx`/`.zx` 新增 `>= 3,000` 行，有效新增 `>= 1,500` 行，保留单 `.zig` 净增 `<= +50`，四类防退化硬阻断 `<= 0`，四类越界零新增，`unref == 0`，所有 `.zx` 文件 `<= 360` 行并过 `zxc format --check` 与 `zxc lint`）
> **计划调整记录**：实测 ZX 编译器严格执行“单非桶文件仅允许一个 `export default function`”（禁止同文件多 `export function`），故将 `M2b` / `M2c` 从单文件改为“单函数单文件 + 桶导出 `index.zx`”子目录布局（与 `std:cli` / `idna/tables/` 一致），并增加共享编译模块 `packages/test/build/url_zx_impl.zig` 以一次编译喂给全部 8 套 URL 一致性测试。

---

## 模块清单与并发轨道

### Round 1（4 轨严格互斥并行）

- [x] **M0：`standard_source_catalog` 压缩与按需解压**（`W0` · `--owns packages/compiler/build/standard.zig packages/compiler/src/zx/modules/standard_sources.zig`）
    - [x] `packages/compiler/build/standard.zig` 将 `"kind": "source"` 条目源码打包为单个 raw-deflate `bundle.z`（`std.compress.flate.Compress`, `.raw`, `.level_9`），清单仅存 `{ specifier, path, module, implementation_path, offset, len }` 与 `uncompressed_len`，单文件净增 `+35` 行（`<= +45`）。
    - [x] `packages/compiler/src/zx/modules/standard_sources.zig` 保持 `isSourceStandard`/`isSourcePath` 零解压查元数据；`augment()` 先扫描输入源码与 `options.packages` 是否引用了任意源码型 `std:*`，未引用时零解压直接返回，命中时按 `std.compress.flate.Decompress` 单次解压并按传递依赖闭包按需注入，单文件净增 `+43` 行（`<= +45`）。

- [x] **M1：`std:json` 全量纯 ZX 实现与完整 RFC 8259 / OOM 回归迁移**（`W1` · `--owns packages/std/src/json packages/test/tests/standard/json packages/test/build/standard_json.zig`）
    - [x] 在 `packages/std/src/json/` 新增 13 个纯 ZX 文件（最长 186 行，已通过 `zxc format --write` 与 `zxc lint`；暂不删 `.zig`，由主控整合阶段统一 `git rm`）。
    - [x] 将 `packages/test/tests/standard/resources/json_test.zig` 全部用例完整迁入 `packages/test/tests/standard/json/` 并移除 `standard-json-resources`。

- [x] **M2a：`std:url` Unicode 18.0.0 IDNA / NFC / Punycode / Bidi / Joiners 纯 ZX**（`W2` · `--owns packages/std/src/url/host/idna`）
    - [x] 由既有 `packages/std/src/url/host/idna/data/{mapping,normalization,properties}.zig` 生成零堆分配紧凑十六进制分片静态数据表模块，并实现 57 个 `.zx` 模块（最长 269 行，`zxc format --write` 与 `zxc lint` 全过，7 组 Unicode 数据逐项校验一致）。

- [x] **M2b：`std:url` 核心模型、scheme 辅助、百分号编解码、IPv4/IPv6 与序列化纯 ZX（子目录单函数布局重试）**（`W3b` · `--owns packages/std/src/url/model.zx --owns packages/std/src/url/scheme --owns packages/std/src/url/percent --owns packages/std/src/url/serialize --owns packages/std/src/url/host/ipv4 --owns packages/std/src/url/host/ipv6`）
    - [x] `packages/std/src/url/model.zx`：仅导出 `Url`, `Resolve`, `Platform`, `FilePath`, `FileUrl` 类型与枚举。
    - [x] `packages/std/src/url/scheme/`：`default_port.zx`、`is_special.zx`、`ascii_lower.zx`、`windows_drive.zx` 与桶 `index.zx`。
    - [x] `packages/std/src/url/percent/`：`model.zx`（`Set` 枚举）、`encode.zx`（无须编码零拷贝返回）、`decode_bytes.zx` 与桶 `index.zx`。
    - [x] `packages/std/src/url/host/ipv4/`：`ends_in_number.zx`、`parse.zx`、`serialize.zx` 与桶 `index.zx`。
    - [x] `packages/std/src/url/host/ipv6/`：`parse.zx`、`serialize.zx` 与桶 `index.zx`。
    - [x] `packages/std/src/url/serialize/`：`format.zx`、`path.zx` 与桶 `index.zx`（共 20 文件全过 `zxc format` 与 `zxc lint`，最长 `< 300` 行）。

### Pilot Checkpoint（Round 1 完成后、Round 2 完成后即核验）

- [x] **M0 试点编译测试**：`packages/compiler` `zig build test` 及 `packages/test` `test-standard-cli`、`test-standard-url-querystring` 全部通过。

### Round 2（2 轨严格互斥并行）

- [x] **M2c：`std:url` Host 解析、WHATWG URL 状态机、Origin、FileURL 与公开导出**（`W4` · `--owns packages/std/src/url/host/parse.zx --owns packages/std/src/url/host/parse_domain.zx --owns packages/std/src/url/host/index.zx --owns packages/std/src/url/origin.zx --owns packages/std/src/url/parser --owns packages/std/src/url/file --owns packages/std/src/url/api --owns packages/std/src/url/index.zx`）
    - [x] `host/{parse,parse_domain,index}.zx`（IPv6、opaque host、domain + IDNA `toAscii` + IPv4 归一化）。
    - [x] `parser/{authority,file,path,parse,validate,index}.zx`（完整 WHATWG 状态机 + `validate.zx` 纯 ASCII 零堆分配快路径）。
    - [x] `origin.zx`（含 `blob:` 二次解析与 tuple origin）。
    - [x] `file/{from_path,to_path,to_bytes,index}.zx`（直接 `import posix from "std:path/posix"` 与 `import win32 from "std:path/win32"`，完整保持 POSIX/Windows 与异常名一致）。
    - [x] `api/{domain_to_ascii,domain_to_unicode,parse,try_parse,can_parse,stringify}.zx` 与公开入口 `index.zx`（27 个文件全过格式化与 `zxc lint`，最长 168 行）。

- [x] **M2d：8 套 URL 资源级一致性套件重接线至编译期纯 ZX `std:url`**（`W5` · `--owns packages/test/tests/standard/resources/url --owns packages/test/build/url_zx_impl.zig --owns packages/test/build/url_parser.zig --owns packages/test/build/url_host.zig --owns packages/test/build/url_idna.zig --owns packages/test/build/url_nfc.zig --owns packages/test/build/url_punycode.zig --owns packages/test/build/url_file.zig --owns packages/test/build/url_primitives.zig --owns packages/test/build/url_api_resources.zig`）
    - [x] 新增 `packages/test/build/url_zx_impl.zig` + 测试专用桥接 `zx_url_bridge.zx` / `zx_impl.zig`，一次性编译纯 ZX `std:url` 并接管 `url_parser`（WPT 9 组）、`url_host`、`url_idna`（6,396 条）、`url_nfc`（NormalizationTest + 111 万身份校验）、`url_punycode`、`url_file`、`url_primitives`（`percent`/`ipv4`/`ipv6`）与 `url_api_resources`（含零堆分配 `canParse` `failing_allocator` 测试），24 个 `.zig` 语法检查与 `.zx` 格式化全过。

### Round 3（主控串行集成、删 Zig 与定向验收）

- [x] **M3：清单切换、原生接口清理与物理删 Zig**
    - [x] 更新 `packages/std/modules.json` 将 `std:json` 与 `std:url` 改为 `"kind": "source"`，清理 `packages/std/src/root.zig` 与 `packages/compiler/build/standard_types.zig`，更新 `packages/test/build.zig` 调用签名。
    - [x] `git rm` `packages/std/interfaces/{json,url}.d.zx`、`packages/std/src/json/*.zig`（4 文件）、`packages/std/src/url/**/*.zig`（28 文件，保留 `license.txt`）与 `packages/test/tests/standard/resources/json_test.zig`。
- [x] **M4：全套受影响构建与测试验收、文档与提交推送**
    - [x] `packages/compiler` `zig build test` + `w496-stage1` + `smoke_stage1.py`（`STAGE1_SMOKE=PASS`，`bin=12.97MB <= 13.00 MB`，`wall=10.88s <= 12.00s`，`max_rss=334MB <= 1200 MB`）
    - [x] 重编 `packages/cli` (`zxc`)
    - [x] 定向跑完：`test-standard-json`、`test-standard-url-querystring`、`test-standard-cli`、`test-url-primitives`、`test-url-punycode`、`test-url-nfc`、`test-url-idna`、`test-url-host`、`test-url-file`、`test-url-parser`、`test-url-api-resources`、`test-url-api`、`test-url-api-library`（6,193 条）、`test-url-api-native`（6,193 条）
    - [x] `zxc format --check`、`zxc lint`、`audit_wave.py --wave-gate`（`AUDIT=PASS POW=PASS`）、`check_repo_rules.py`、`npm run test:rules`（49/49）
    - [x] 更新 `todos_self_hosted.md`、`waves/wave-496.md`、`HANDOFF.md`，提交并推送 `origin master`。

---

## 模块间接口契约（Round 1 -> Round 2 对齐，1-default-function-per-file）

1. **`packages/std/src/url/host/idna/index.zx`**（`M2a` 已锁定导出 -> `M2c`/`M2d` 使用）：
    - `normalizeNfc(in: u32[]): u32[]`
    - `decodePunycode(in: string): u32[] throws { InvalidPunycode }`
    - `encodePunycode(in: u32[]): string throws { InvalidPunycode }`
    - `toAscii(in: string): string throws { InvalidDomain, InvalidPunycode }`
    - `toUnicode(in: string): string throws { InvalidDomain, InvalidPunycode }`
    - `decodeUtf8Points(in: string): u32[] throws { InvalidDomain }`
    - `encodeUtf8Points(in: u32[]): string`
2. **`packages/std/src/url/model.zx` & `packages/std/src/url/scheme/index.zx`**（`M2b` 导出）：
    - `model.zx`（纯类型）：`Url`, `Resolve`, `Platform`, `FilePath`, `FileUrl`
    - `scheme/index.zx`：`defaultPort(in: string): u16?`, `isSpecial(in: string): bool`, `asciiLower(in: string): string`, `isWindowsDrive(in: { input: string, normalized: bool }): bool`
3. **`packages/std/src/url/percent/index.zx`**（`M2b` 导出）：
    - `Set`（`Control`, `Fragment`, `Query`, `SpecialQuery`, `Path`, `Userinfo`, `Component`）
    - `encode(in: { input: string, set: Set }): string`
    - `decodeBytes(in: string): u8[]`
4. **`packages/std/src/url/host/ipv4/index.zx` & `host/ipv6/index.zx`**（`M2b` 导出）：
    - `ipv4/index.zx`：`endsInNumber(in: string): bool`, `parse(in: string): u32 throws { InvalidIpv4 }`, `serialize(in: u32): string`
    - `ipv6/index.zx`：`parse(in: string): u16[] throws { InvalidIpv6 }`, `serialize(in: u16[]): string`
5. **`packages/std/src/url/serialize/index.zx`**（`M2b` 导出）：
    - `format(in: { url: Url, exclude_fragment: bool }): string`, `path(in: Url): string`（或按需 `stringify` / `pathname`，严禁造 3 行纯转发壳触发 lint）
