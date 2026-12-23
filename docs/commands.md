# コマンド一覧

NEET_OS でユーザーが直接操作するコマンドと、保守・セットアップ用スクリプトのリファレンスです。

## 早見表

| コマンド | 主な用途 | 備考 |
| --- | --- | --- |
| `neet` (`neet-helper`) | OS のビルド・切り替え・差分確認・世代管理・GC | 新世代の統合 CLI |
| `neet-rebuild` | OS のビルド・切り替え・ブート更新 | シェルスクリプト版 |
| `neet-gc` | 古い世代削除・`nix-store --gc`・ブート同期 | シェルスクリプト版 |
| `neet-install` | 新規ディスクへのインストール | `install.sh` |
| `disk-setup` / `neet-disk` | ディスクのフォーマット・マウント・イメージ生成 | `system.build.diskTool` が `neet-disk` |
| `neet-secret` | age シークレットの復号・表示 | Rust CLI |
| `neet-secret-edit` | `.age` シークレットの復号・編集・再暗号化 | シェルスクリプト |
| `neet-tpm-enroll` | TPM 2.0 NVRAM への age マスター鍵の封印 | root 必須 |
| `esp-sync` | ESP へのカーネル / UKI 同期・署名・GC | Rust CLI |
| `neet-activate` | システムの起動時初期化・切り替え・電源操作 | Rust CLI |
| `poweroff` / `reboot` | 電源オフ・再起動 | `neet-activate` の setuid wrapper |

---

## `neet` (`neet-helper`)

OS のビルド、切り替え、世代管理を行う日常運用向け CLI です。

### `neet os switch`

システムをビルドし、現在の構成との差分を表示してから切り替えます。

```text
neet os switch [FLAKE_PATH] [-y|--yes] [-f|--force] [-a|--attr <ATTR>]
```

| 引数・オプション | 説明 |
| --- | --- |
| `FLAKE_PATH` | 対象 flake のパス（デフォルト: 環境変数 `NEET_FLAKE`、未設定時は `/etc/neet-os`） |
| `-y`, `--yes` | 確認プロンプトを出さずに切り替えを実行する |
| `-f`, `--force` | 特権側切り替えに force フラグを渡す |
| `-a`, `--attr <ATTR>` | ビルド対象の属性名を指定する |

### `neet os diff`

ビルド結果と現在の構成の差分だけを表示します。

```text
neet os diff [FLAKE_PATH] [-a|--attr <ATTR>]
```

### `neet os boot`

システムをビルドし、次回起動用の世代として登録します。

```text
neet os boot [FLAKE_PATH] [-a|--attr <ATTR>]
```

### `neet os list`

システムプロファイルの世代一覧を表示します。

```text
neet os list
```

### `neet os gc`

古い世代の削除と GC を行います。

```text
neet os gc [GENERATIONS] [--keep-direnv <BOOL>]
```

| 引数・オプション | 説明 |
| --- | --- |
| `GENERATIONS` | 残す世代数・日数・または削除する世代番号（デフォルト: `+5`） |
| `--keep-direnv <BOOL>` | `nix-direnv` の開発環境キャッシュを保護する（デフォルト: 環境変数 `NEET_KEEP_DIRENV`、未設定時は `true`） |

> `neet priv` は `neet-admin-server` から呼ばれる内部用サブコマンドであり、通常は直接実行しません。

---

## `neet-rebuild`

`flake` の `packages.x86_64-linux.default` をビルドし、プロファイル更新・ブートローダ更新・稼働中切り替えを行うスクリプトです。

```text
neet-rebuild <switch|boot|build> [flake-path]
```

| 引数・環境変数 | 説明 |
| --- | --- |
| `switch` / `boot` / `build` | `build` はビルドのみ。`boot` はプロファイルとブートローダ更新まで。`switch` は安全な場合にライブ切り替えまで実行する |
| `flake-path` | 対象 flake のパス（デフォルト: `/etc/neet-os`） |
| `FORCE=1` | `/run/booted-system/neet.json` と新しい `neet.json` に差分があっても強制的にライブ切り替えを実行する |

`switch` 時には `neet-activate switch "$CORE"` に加えて、`/run/s6-rc` と `$CORE/s6-rc` が存在すれば `s6-rc-update` も実行します。

---

## `neet-gc`

システムプロファイルの古い世代削除、`nix-store --gc`、およびブートローダ同期（`install-bootloader`）をまとめて行うスクリプトです。

```text
neet-gc [TARGET_GENS]
```

| 引数 | 説明 |
| --- | --- |
| `TARGET_GENS` | `nix-env --delete-generations` に渡す指定（デフォルト: `+5`） |

例:

```text
neet-gc +5      # 最新 5 世代を残して削除
neet-gc 30d     # 30 日以上前の世代を削除
neet-gc 12 13   # 世代 12, 13 を削除
```

---

## `neet-install`

新規ディスクの初期化・マウント・`toplevel` 転送・第1世代プロファイル作成・`chroot` でのブートローダ導入までを一括で実行するインストーラスクリプトです。終了時に `trap` で疑似ファイルシステムとマウントポイントを解除します。

```text
neet-install --flake <uri#host> --device <DEV> [--mount-point <DIR>]
```

| オプション | 説明 |
| --- | --- |
| `--flake <uri#host>` | インストール対象の flake URI（必須） |
| `--device <DEV>` | インストール先ブロックデバイス（例: `/dev/sdX`, `/dev/nvmeXn1`）（必須） |
| `--mount-point <DIR>` | 作業用マウント先（デフォルト: `/mnt`） |

---

## `disk-setup` / `neet-disk`

`disk-plan.json` に従ってディスクのフォーマット、マウント、ディスクイメージ生成を行います。

ホスト設定から生成される `system.build.diskTool`（`neet-disk`）は、該当ホストの `disk-plan.json` と必要なツール群の `PATH` をあらかじめ埋め込んだラッパーです。`neet-disk` を使う場合は `<plan.json>` 引数は不要です。

### `format`

ディスクをパーティション作成・フォーマットします。`--yes` を付けない場合は dry-run になり、何も変更せず実行予定のコマンドだけを表示します。

```text
disk-setup format <plan.json> [--disk NAME] [--device DEV] [--yes] [--force]
neet-disk format [--disk NAME] [--device DEV] [--yes] [--force]
```

| オプション | 説明 |
| --- | --- |
| `--disk NAME` | 複数ディスク定義がある場合に操作対象のディスク名を指定する |
| `--device DEV` | `plan.json` の `device` を上書きする（`device = null` の場合は必須） |
| `--yes` | 実際に変更を適用する（省略時は dry-run） |
| `--force` | 既存のファイルシステムやパーティションテーブルのシグネチャがあっても続行する |

### `mount`

`plan.json` の全ファイルシステムを `<root>` 配下にマウントします（LUKS 解錠・btrfs subvolume の階層順マウントに対応）。起動時リセット（`resetOnBoot`）は無効化されているため、インストールやレスキューで非破壊マウントとして使えます。

```text
disk-setup mount <plan.json> <root> [--disk NAME --device DEV]
neet-disk mount <root> [--disk NAME --device DEV]
```

| 引数・オプション | 説明 |
| --- | --- |
| `<root>` | マウント先ルートディレクトリ（例: `/mnt`） |
| `--disk NAME` | 上書き対象のディスク名 |
| `--device DEV` | `plan.json` の `device` を上書きする |

### `image`

`plan.json` からディスクイメージファイルを生成します。

```text
disk-setup image <plan.json> --out FILE --size-m N [--disk NAME] --tree DIR... [--work DIR]
```

| オプション | 説明 |
| --- | --- |
| `--out FILE` | 出力イメージファイルのパス |
| `--size-m N` | イメージサイズ（MiB） |
| `--disk NAME` | 対象ディスク名 |
| `--tree DIR` | 流し込むディレクトリツリー（複数指定可） |
| `--work DIR` | 作業ディレクトリ（省略時は一時ディレクトリを作成） |

---

## `neet-secret`

age ベースのシークレット管理ツールです。SSH ホスト鍵または TPM 2.0 を使って復号します。

### `neet-secret decrypt`

マニフェストに記載されたシークレットを復号して出力ディレクトリへ展開します。

```text
neet-secret decrypt [OPTIONS]
```

| オプション | 説明 |
| --- | --- |
| `-m`, `--manifest <PATH>` | マニフェスト JSON のパス（デフォルト: `/etc/secrets-manifest.json`） |
| `-k`, `--key <PATH>` | SSH 秘密鍵のパス（デフォルト: `/var/lib/sshd/ssh_host_ed25519_key`） |
| `--tpm` | SSH 鍵の代わりに TPM 2.0 を使って復号する |
| `--tpm-nv-index <INDEX>` | TPM NV インデックス（10進数または `0x...` 形式） |
| `--tpm-pub-key <PATH>` | TPM 公開鍵のパス |
| `-o`, `--out-dir <PATH>` | 復号先のディレクトリ（デフォルト: `/run/secrets`） |

### `neet-secret print`

単一のシークレットファイルを復号して出力します。`--tpm` か `--key` のどちらかが必須です。

```text
neet-secret print <FILE> (--tpm | -k|--key <PATH>) [--tpm-nv-index <INDEX>] [--tpm-pub-key <PATH>]
```

---

## `neet-secret-edit`

`.age` シークレットファイルを一時領域（書き込み可能なら `/dev/shm`、それ以外は `$TMPDIR` / `/tmp`）に復号してエディタで編集し、再暗号化して保存します。終了時に一時ファイルを `shred -u`（失敗時は `rm -f`）で削除します。

```text
neet-secret-edit [-i <identity_file>] [-r <recipient_key>...] [--no-trim] <target.age>
```

| オプション・環境変数 | 説明 |
| --- | --- |
| `-i`, `--identity <FILE>` | 復号に使う秘密鍵（デフォルト: 環境変数 `NEET_SECRET_IDENTITY`、未設定時は Nix 側の設定値） |
| `-r`, `--recipient <KEY>` | デフォルト公開鍵リストに追加する受信者公開鍵（複数指定可） |
| `--no-trim` | 単一行シークレットでも末尾の改行を自動削除しない |
| `EDITOR` | 使用するエディタ（デフォルト: `vim`） |

既存ファイルの復号時に秘密鍵ファイルが見つからなくても、`/dev/tpmrm0` と `neet-secret` が使える環境であれば自動的に `neet-secret print --tpm` で復号します。

---

## `neet-tpm-enroll`

TPM 2.0 NVRAM に新しい age マスター鍵ペアの秘密鍵を封印する初期セットアップ用スクリプトです（root 権限必須）。

```text
neet-tpm-enroll
```

固定設定:

| 項目 | 値 |
| --- | --- |
| `TPM2TOOLS_TCTI` | `device:/dev/tpmrm0` |
| NV インデックス | `0x01500000`（128 バイト） |
| ポリシー | `PolicyAuthorize` + `PolicyPCR`（`sha256:7`） |
| 参照する公開鍵 | `/var/lib/sbctl/keys/tpm-pcr.pub.pem` |

実行後、出力された `age1...` 公開鍵を `neet.security.secrets.editor.publicKeys` に追記して使います。

---

## `esp-sync`

ESP（EFI System Partition）へカーネル / initrd または UKI を同期し、セキュアブート署名・TPM PCR 11 予測署名・古い世代の GC を行います。

```text
esp-sync [OPTIONS] <boot-dir>
```

| 引数・オプション | 説明 |
| --- | --- |
| `<boot-dir>` | 同期対象の ESP マウントポイント |
| `--profiles <DIR>` | 世代プロファイルディレクトリ |
| `--key <db.key>` | セキュアブート署名用の秘密鍵 |
| `--cert <db.crt>` | セキュアブート署名用の証明書 |
| `--tpm-key <KEY>` | PCR 11 予測署名用の秘密鍵 |
| `--tpm-pub <PEM>` | PCR 11 予測署名用の公開鍵 |
| `--max-generations <N>` | 残す最大世代数（1 以上） |
| `--gc-only` | 古い世代のファイル削除のみ実行する |

---

## `neet-activate`

システムの起動時初期化および稼働中の切り替えを行うバイナリです。通常はブート処理や `neet os switch` / `neet-rebuild` から呼ばれます。

```text
neet-activate <core>
neet-activate switch <core> [--keep-booted-kernel-bound]
neet-activate poweroff
neet-activate reboot
```

| 呼び出し方 | 説明 |
| --- | --- |
| `<core>` | 起動時の初期化（`/etc` 同期、マウント、世代リンク、state 生成、wrapper、モジュール、ファームウェア、ネットワーク、ユーザー s6-rc） |
| `switch <core>` | 稼働中の動的切り替え（`--keep-booted-kernel-bound` 指定時は稼働中カーネルの `/lib/modules` と firmware を保持） |
| `poweroff` / `reboot` | 電源オフ・再起動を実行（`poweroff` / `reboot` という名前で setuid wrapper 経由で直接実行可能） |
