CLI は ZX/RX モジュールのコンパイル、ソースの整形・静的検査、パッケージ管理、形式検証、およびハードウェア生成を行います。リポジトリからビルドすると `zig-out/bin/zxc` が得られ、`PATH` に追加すれば `zxc` として直接実行できます。

### コンパイルとビルド

```sh
zxc packages/cli/examples/quote.zx --out /tmp/quote.zig
zxc build main.rx --out ./app
zxc build pkg.yaml --mode lib --out ./dist/pkg
zxc build main.rx --host node --out addon.node
zxc build main.rx --out ./app --watch --run -- --port 8080
```

| コマンド            | 目的                                                                                                                                              |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| `zxc <source>`      | `.zx` または `.rx` エントリから Zig ソースを出力（`--out`）                                                                                       |
| `zxc build <input>` | 実行ファイル、Node アドオン（`--host node`）、またはライブラリ（`--mode lib`）をビルド（`--target`、`--cpu`、`--optimize`、`--watch --run` 対応） |

### 整形・Lint・検査

```sh
zxc format packages/cli/examples/quote.zx --write
zxc lint pkg.yaml --semantic --report-unreferenced
zxc check src --check-ownership
zxc check-rx --entry main.rx --project pkg.yaml
zxc report-unreferenced --reports comp.json cli=cli.json --fail-on-findings
```

| コマンド                  | 目的                                                                                                                                     |
| ------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| `zxc format`              | `.zx`、`.rx`、設定ファイルを整形（`--check`、`--write`、`--kind`）                                                                       |
| `zxc lint`                | 単一ファイル、設定、意味解析グラフ（`--semantic`）、ワークスペース（`--workspace`）を検査                                                |
| `zxc check`               | 所有権、コピー警告、未参照コードを含めて `.zx`/`.rx` やディレクトリを検査                                                                |
| `zxc check-rx`            | RX モジュール群または `--entry` 指定の RX/Gateway/State プロジェクトを検証                                                               |
| `zxc map`                 | モジュールのパス、公開シグネチャ（`--sig`）、依存関係と副作用（`--deps`）を一覧表示。`--json` で JSON 出力                               |
| `zxc show`                | モジュールの詳細を表示し、`--callers` で呼び出し元を検索。`--json` で JSON 出力                                                          |
| `zxc profile`             | 生成された Zig コードのコピー、メモリ割り当て、境界チェックを静的に集計（`--static`）。`--compare` で基準値と比較、`--json` で JSON 出力 |
| `zxc test`                | 変更に応じて影響するテストを分類・キャッシュ・実行（`--changed`、`--since`、`--classify-only`、`--json`）                                |
| `zxc report-unreferenced` | パッケージ横断の未参照コード JSON レポートを統合                                                                                         |

### 形式検証とハードウェア出力

| コマンド     | 目的                                                                     |
| ------------ | ------------------------------------------------------------------------ |
| `zxc verify` | モジュールまたは `pkg.yaml` の SMT 形式検証を実行（`--solver`、`--out`） |
| `zxc fpga`   | ZX ソースから SystemVerilog を生成（`--out`、任意で `--clocked`）        |

### パッケージ管理

`zxc pkg` でマニフェスト、ロックファイル、ワークスペース、レジストリ解決を管理します：

- `zxc pkg init` — 新しい `pkg.yaml` を作成
- `zxc pkg install` — 依存関係を解決して `pkg.lock.json` を更新
- `zxc pkg inspect` — マニフェストのメタデータを JSON 出力
- `zxc pkg workspace` — ワークスペースメンバーと構成を検査
- `zxc pkg graph` — 解決済み依存グラフを表示
- `zxc pkg index` — レジストリインデックス内のパッケージを表示
- `zxc pkg resolve` — インデックスからバージョン範囲を解決

スコープ付きパッケージは `pkg.yaml`（`name`、`dependencies`、および `workspace:~scope/pkg@^1.0.0` のような `workspace:` 指定）で `~scope/pkg` 形式を使用します。`@` はパスプレフィックス専用です。また、`pkg.yaml` の `prefixes` にパッケージ全体のパス別名（例: `"@ops": shared/ops`）を定義し、`@ops/<subpath>` としてインポートできます。

### ヘルプとパス解決

すべての階層で `--help` または `-h`（`zxc --help`、`zxc build --help`、`zxc pkg --help`、`zxc pkg init --help`）が使えます。

相対インポート（`./`、`../`、`../../`）と数値指定の親階層パス（`..N/`）は、所属パッケージルート内でインポート元ファイルから解決します。祖先ディレクトリアンカー（`^<dir>/`）、パッケージルート `@/`、および `@<prefix>/` 別名は所属パッケージルート（プロジェクト設定がない場合は CLI の作業ディレクトリ）から解決し、スコープ付き外部パッケージには `~scope/pkg` を使用します。ローカルと自動化で同じ意味になるよう、意図したプロジェクトルートから実行してください。

続いて[診断](/docs/troubleshooting)または [Zig ホストとの統合](/docs/host-integration)を読んでください。
