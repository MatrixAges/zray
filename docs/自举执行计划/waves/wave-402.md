# Wave 402: H-L4 清零 json_codec/decode 最后 7 个超 360 行 `.zx` 模块并封口门禁

**结论**：完成 `H-L` 最终批次并收口 `[x] H-L` / `[x] H-clean`——提取 6 个共享 AST 构造辅助模块并按职责拆分 `packages/genz/src/analysis/host/json_codec/decode/` 最后 7 个超长 `.zx` 文件（全目录最高 `352L`），同步在 [check_repo_rules.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/check_repo_rules.py) 启用核心包非 `.d.zx` `.zx <= 360` 行硬门禁与单测，全仓 7 核心包默认 `zxc lint --no-comments`（不传 `--max-lines`）零错误清零。

- **Smoke**: `bin=12.99 MB`（`13,620,432 B`，`bootstrap-stage Segment __TEXT=13,406,570 B`，较 W401 `-10,080 B`），`wall=8.39s`，`max_rss=277MB`
- **Verify**: `Tier 1 12/12 PASS (416.1s)`, `test-json-enum` + `test-json-integer` PASS, `test_repo_rules.py` 31/31 OK, 4 manifest `ownership total=0`, `unref=0`, `REPO_RULES=PASS`, `AUDIT=PASS`

## 核心改动

- **共享 AST 构造辅助**：在 `decode/` 与 `util/` 抽出 `fail_if`、`close_labeled_loop`、`validate_utf8`、`in_range`、`expect_starter` 与 `string_byte_checks`，同步折叠 `list_open`/`integer_decimal_digits` 与 `object_open`（387L→338L），净回收约 10 KB `__TEXT`。
- **字符串解码拆分**：`string`（592L→254L）拆出 `string_scan`（222L）；`string_unicode`（696L→208L）拆出 `string_unicode_surrogate`（352L）与 `string_unicode_encode`；`string_escape`（757L→322L）拆出 `string_escape_init` 与 `string_escape_sequence`（317L）。
- **数值扫描与定标拆分**：`number_scan_unquoted`（474L→286L）拆出 `number_scan_predicates`；`integer_decimal`（718L→252L）拆出 `integer_decimal_accumulate`（243L）与 `integer_decimal_finalize`（324L）；`integer_decimal_scan`（821L→336L）拆出 `integer_decimal_fraction`、`integer_decimal_exponent`（237L）与 `integer_decimal_exp_digits`（206L）。
- **硬门禁与收口**：`check_repo_rules.py` 增加 `check_core_zx_line_limit`（`CORE_MAX_ZX_LINES = 360`，含 `test_repo_rules.py` 覆盖），全 7 核心包默认 `zxc lint --no-comments`（无 `--max-lines`）`exit=0`，勾选 `[x] H-L` / `[x] H-clean`。
- **Diff**: 9 既有模块精简并新抽 17 个职责模块（`new_files=17`, `EFF_RX_ZX +127`, `raw +3180/-2852 net +328`, `unref=0`, `micro_wrap=0`），生产 `.zig` `+0 -0`，`SEED_NET=+0`。
