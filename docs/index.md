# NEET_OS

NEET_OS は、s6-rc と Rust 製ツール群（`inieet`）で構築された最小構成の Nix ベース OS です。

外部モジュールを寄せ集めて繋ぎ合わせるのではなく、日常運用からレスキューまで1つの設計で揃えることを目指しています。ちなみに `inieet` は、当初 stage1 用の Rust 製 `init` を書くつもりで名付けた `init` + `neet` の造語ですが、結局 Rust 製 `init` は不要になり、今やその名残はありません。

## 主な構成要素

- **ディスク構築・マウント** (`modules/disks`, `neet-disk`, `neet-mount`)
  パーティション宣言から `disk-plan.json`・`boot.fileSystems`・LUKS 設定を導出し、フォーマット・イメージ生成・非破壊マウントまで扱えます。
- **Impermanence** (`modules/filesystems/impermanence.nix`, `neet-mount`)
  起動時に btrfs subvolume を退避・再作成する `resetOnBoot` を内蔵しています。
- **セキュアブート・UKI・TPM2・Secret 管理** (`neet-uki`, `esp-sync`, `neet-secret`)
  EFI 署名、PCR 11 予測署名、age ベースのシークレット復号を統合しています。
- **システム・ユーザーサービス管理** (`s6-rc`, `neet-activate`)
  システム領域とユーザー領域の s6-rc サービス・`/etc`・state ディレクトリ・wrapper を一括で同期します。

## ドキュメント

- [コマンド一覧](commands.html) — 日常運用・ディスク操作・シークレット管理・保守用 CLI
- [オプション一覧](options.html) — `modules/` 配下のモジュールオプションリファレンス
- [検索](search.html) — ドキュメントとオプションの横断検索
