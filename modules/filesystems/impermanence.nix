{
  config,
  lib,
  ...
}: let
  cfg = config.impermanence;
  fileSystems = config.boot.fileSystems;

  # 1. ルートと永続ストレージのマウント情報
  rootFs = fileSystems."/" or {};
  rootFsType = rootFs.fsType or "";
  persistFs = fileSystems.${cfg.persistPath} or null;
  resetMounts = lib.filterAttrs (n: fs: fs.resetOnBoot) fileSystems;

  # --- ディレクトリの正規化 ---
  normalizedDirs =
    map (
      d:
        if builtins.isString d
        then {
          path = d;
          user = "root";
          group = "root";
          mode = "0755";
        }
        else d
    )
    cfg.directories;

  dirPaths = map (d: d.path) normalizedDirs;

  # --- ★ 1. ファイルの正規化 ---
  normalizedFiles =
    map (
      f:
        if builtins.isString f
        then {
          path = f;
          user = "root";
          group = "root";
          mode = "0644";
        }
        else f
    )
    cfg.files;

  filePaths = map (f: f.path) normalizedFiles;

  # 検査用パスリスト
  allPaths = dirPaths ++ filePaths;
  duplicatePaths = lib.filter (p: lib.count (x: x == p) allPaths > 1) (lib.unique allPaths);
  relativePaths = lib.filter (p: !(lib.hasPrefix "/" p)) allPaths;
  underPersist = lib.filter (p: p == cfg.persistPath || lib.hasPrefix "${cfg.persistPath}/" p) allPaths;
in {
  options.impermanence = {
    enable = lib.mkEnableOption "Impermanence (stateless root)";

    persistPath = lib.mkOption {
      type = lib.types.str;
      default = "/persist";
      description = "永続化データを保存するストレージのマウント先";
    };

    directories = lib.mkOption {
      type = lib.types.listOf (lib.types.either lib.types.str (lib.types.submodule {
        options = {
          path = lib.mkOption {
            type = lib.types.str;
            description = "永続化するディレクトリパス";
          };
          user = lib.mkOption {
            type = lib.types.str;
            default = "root";
            description = "所有ユーザー";
          };
          group = lib.mkOption {
            type = lib.types.str;
            default = "root";
            description = "所有グループ";
          };
          mode = lib.mkOption {
            type = lib.types.str;
            default = "0755";
            description = "パーミッション（8進数文字列 例: '0755'）";
          };
        };
      }));
      default = [];
      example = [
        "/var/log"
        {
          path = "/home/neet";
          user = "neet";
          group = "users";
          mode = "0700";
        }
      ];
      description = "永続化するディレクトリ群（bind mount され、所有権も自動設定されます）";
    };

    # ★ 2. files オプション
    files = lib.mkOption {
      type = lib.types.listOf (lib.types.either lib.types.str (lib.types.submodule {
        options = {
          path = lib.mkOption {
            type = lib.types.str;
            description = "永続化するファイルパス";
          };
          user = lib.mkOption {
            type = lib.types.str;
            default = "root";
            description = "所有ユーザー";
          };
          group = lib.mkOption {
            type = lib.types.str;
            default = "root";
            description = "所有グループ";
          };
          mode = lib.mkOption {
            type = lib.types.str;
            default = "0644";
            description = "パーミッション（8進数文字列 例: '0644'）";
          };
        };
      }));
      default = [];
      example = [
        "/etc/machine-id"
      ];
      description = "永続化する単一ファイル群（bind mount され、空ファイル準備と権限設定が行われます）";
    };
  };

  config = lib.mkIf cfg.enable {
    # 1. パス一覧を使って bind マウントを定義
    boot.fileSystems =
      (lib.genAttrs dirPaths (dir: {
        device = "${cfg.persistPath}${dir}";
        fsType = "none";
        options = ["bind"];
        isFile = false;
        neededForBoot = false;
        requires = [cfg.persistPath];
      }))
      // (lib.genAttrs filePaths (file: {
        device = "${cfg.persistPath}${file}";
        fsType = "none";
        options = ["bind"];
        isFile = true; # ★ ファーストクラスオプションで宣言！
        neededForBoot = false;
        requires = [cfg.persistPath];
      }));

    # 2. ディレクトリの作成・権限定義
    system.stateDirectories =
      lib.concatMap (d: [
        {
          path = "${cfg.persistPath}${d.path}";
          inherit (d) mode user group;
        }
        {
          path = d.path;
          inherit (d) mode user group;
        }
      ])
      normalizedDirs;

    # ★ 3. ファイルの作成・権限定義
    system.stateFiles =
      lib.concatMap (f: [
        {
          path = "${cfg.persistPath}${f.path}";
          inherit (f) mode user group;
        }
        {
          path = f.path;
          inherit (f) mode user group;
        }
      ])
      normalizedFiles;

    # 4. アサーションチェック
    assertions = [
      {
        assertion = builtins.elem rootFsType ["tmpfs" "btrfs"];
        message = "Impermanence: ルート (/) は tmpfs または btrfs である必要があります。(現在: ${rootFsType})";
      }
      {
        assertion = rootFsType != "btrfs" || (rootFs.resetOnBoot or false);
        message = "Impermanence: ルートが btrfs の場合、boot.fileSystems.\"/\".resetOnBoot = true が必要です。";
      }
      {
        assertion = !(builtins.hasAttr cfg.persistPath resetMounts);
        message = "Impermanence: 永続化ストレージ (${cfg.persistPath}) に resetOnBoot = true が設定されています！データが消去されてしまいます。";
      }
      {
        assertion = rootFsType != "tmpfs" || persistFs != null;
        message = "Impermanence: ルートが tmpfs ですが、${cfg.persistPath} に実ディスクが割り当てられていません。";
      }
      {
        assertion = persistFs == null || (persistFs.neededForBoot or false);
        message = "Impermanence: ${cfg.persistPath} には neededForBoot = true が必要です。";
      }
      {
        assertion = duplicatePaths == [];
        message = "Impermanence: directories または files に重複したパスがあります: ${toString duplicatePaths}";
      }
      {
        assertion = relativePaths == [];
        message = "Impermanence: directories および files は絶対パスで指定してください: ${toString relativePaths}";
      }
      {
        assertion = underPersist == [];
        message = "Impermanence: ${cfg.persistPath} 配下のパスは指定できません: ${toString underPersist}";
      }
      {
        assertion = !(rootFs.resetOnBoot or false) || (fileSystems ? "/nix" || fileSystems ? "/nix/store");
        message = "Impermanence: ルートが resetOnBoot = true ですが、/nix または /nix/store のマウント定義がありません！Nix Store が退避・消去されてしまいます。";
      }
      {
        assertion = !((fileSystems."/nix" or {}).resetOnBoot or false) && !((fileSystems."/nix/store" or {}).resetOnBoot or false);
        message = "Impermanence: /nix または /nix/store に resetOnBoot = true が設定されています！OSが破壊されます。";
      }
      {
        assertion = lib.all (fs: !fs.resetOnBoot || fs.neededForBoot) (lib.attrValues fileSystems);
        message = "Impermanence: resetOnBoot = true を設定したファイルシステムは、すべて neededForBoot = true である必要があります。";
      }
    ];
  };
}
