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
      description = "Mount point of the storage holding persisted data";
    };

    directories = lib.mkOption {
      type = lib.types.listOf (lib.types.either lib.types.str (lib.types.submodule {
        options = {
          path = lib.mkOption {
            type = lib.types.str;
            description = "Directory path to persist";
          };
          user = lib.mkOption {
            type = lib.types.str;
            default = "root";
            description = "Owning user";
          };
          group = lib.mkOption {
            type = lib.types.str;
            default = "root";
            description = "Owning group";
          };
          mode = lib.mkOption {
            type = lib.types.str;
            default = "0755";
            description = "Permissions (octal string, e.g. '0755')";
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
      description = "Directories to persist (bind-mounted with ownership configured automatically)";
    };

    # ★ 2. files オプション
    files = lib.mkOption {
      type = lib.types.listOf (lib.types.either lib.types.str (lib.types.submodule {
        options = {
          path = lib.mkOption {
            type = lib.types.str;
            description = "File path to persist";
          };
          user = lib.mkOption {
            type = lib.types.str;
            default = "root";
            description = "Owning user";
          };
          group = lib.mkOption {
            type = lib.types.str;
            default = "root";
            description = "Owning group";
          };
          mode = lib.mkOption {
            type = lib.types.str;
            default = "0644";
            description = "Permissions (octal string, e.g. '0644')";
          };
        };
      }));
      default = [];
      example = [
        "/etc/machine-id"
      ];
      description = "Single files to persist (bind-mounted with empty files and permissions prepared)";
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
        message = "Impermanence: root (/) must be tmpfs or btrfs (current: ${rootFsType}).";
      }
      {
        assertion = rootFsType != "btrfs" || (rootFs.resetOnBoot or false);
        message = "Impermanence: when root is btrfs, boot.fileSystems."/".resetOnBoot = true is required.";
      }
      {
        assertion = !(builtins.hasAttr cfg.persistPath resetMounts);
        message = "Impermanence: persistent storage (${cfg.persistPath}) has resetOnBoot = true; data would be wiped.";
      }
      {
        assertion = rootFsType != "tmpfs" || persistFs != null;
        message = "Impermanence: root is tmpfs, but no backing disk is assigned to ${cfg.persistPath}.";
      }
      {
        assertion = persistFs == null || (persistFs.neededForBoot or false);
        message = "Impermanence: ${cfg.persistPath} requires neededForBoot = true.";
      }
      {
        assertion = duplicatePaths == [];
        message = "Impermanence: duplicate paths found in directories or files: ${toString duplicatePaths}";
      }
      {
        assertion = relativePaths == [];
        message = "Impermanence: directories and files must be specified as absolute paths: ${toString relativePaths}";
      }
      {
        assertion = underPersist == [];
        message = "Impermanence: paths under ${cfg.persistPath} cannot be specified: ${toString underPersist}";
      }
      {
        assertion = !(rootFs.resetOnBoot or false) || (fileSystems ? "/nix" || fileSystems ? "/nix/store");
        message = "Impermanence: root has resetOnBoot = true, but no /nix or /nix/store mount is defined; the Nix store would be stashed or lost.";
      }
      {
        assertion = !((fileSystems."/nix" or {}).resetOnBoot or false) && !((fileSystems."/nix/store" or {}).resetOnBoot or false);
        message = "Impermanence: /nix or /nix/store has resetOnBoot = true; this would break the OS.";
      }
      {
        assertion = lib.all (fs: !fs.resetOnBoot || fs.neededForBoot) (lib.attrValues fileSystems);
        message = "Impermanence: all filesystems with resetOnBoot = true must have neededForBoot = true.";
      }
    ];
  };
}
