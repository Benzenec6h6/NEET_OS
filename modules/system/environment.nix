{
  pkgs,
  lib,
  config,
  ...
}: let
  neetRebuild = pkgs.writeShellScriptBin "neet-rebuild" (builtins.readFile ./rebuild.sh);
  neetGC = pkgs.writeShellScriptBin "neet-gc" (builtins.readFile ./gc.sh);
  neetInstall = pkgs.writeShellScriptBin "neet-install" (builtins.readFile ./install.sh);
in {
  options = {
    environment.systemPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [];
      description = "Packages installed system-wide";
    };

    environment.pathsToLink = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "Directories symlinked into system-path";
    };

    environment.execline = lib.mkOption {
      type = lib.types.package;
      default = pkgs.execline;
      description = "execline package depended on by PID 1 init";
    };

    system.path = lib.mkOption {
      internal = true;
      type = lib.types.path;
      description = "System-wide merged environment (equivalent to /run/current-system/sw)";
    };
  };

  config = {
    # システム必須パッケージ
    environment.systemPackages = with pkgs; [
      neetRebuild
      neetGC
      neetInstall
      config.environment.execline

      # 基本 UNIX コマンド
      util-linux
      findutils
      diffutils
      iputils
      gnugrep
      gawk
      procps
      which
      less
    ];

    environment.variables = {
      PATH = [
        "/run/wrappers/bin"
        "/run/current-system/bin"
        "/bin"
        "/sbin"
      ];
      TERM = "linux";
      NIX_REMOTE = "daemon";
      SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
      CURL_CA_BUNDLE = "/etc/ssl/certs/ca-certificates.crt";
    };

    environment.pathsToLink = [
      "/bin"
      "/sbin"
      "/share/vulkan"
    ];

    system.path = pkgs.buildEnv {
      name = "system-path";
      paths =
        config.environment.systemPackages
        ++ lib.optionals (config.hardware.graphics.enable or false) [
          (pkgs.runCommand "graphics-drivers-syspath" {} ''
            mkdir -p $out
            ln -s ${config.system.build.graphicsDrivers} $out/graphics-drivers
            ${lib.optionalString (config.hardware.graphics.enable32Bit or false) ''
              ln -s ${config.system.build.graphicsDrivers32} $out/graphics-drivers-32bit
            ''}
          '')
        ];
      pathsToLink = config.environment.pathsToLink;
      ignoreCollisions = true;

      postBuild = ''
        find $out/bin -maxdepth 1 -name ".*-wrapped" -type l -delete

        if [ -x $out/bin/glib-compile-schemas -a -w $out/share/glib-2.0/schemas ]; then
          $out/bin/glib-compile-schemas $out/share/glib-2.0/schemas
        fi
      '';
    };

    # 最重要システム設定ファイル
    environment.etc."nsswitch.conf".text = ''
      passwd:         files
      group:          files
      shadow:         files

      hosts:          files dns
      networks:       files
    '';

    environment.etc."os-release".text = ''
      NAME="NEET OS"
      ID=neet-os
      PRETTY_NAME="NEET OS v0.1"
    '';
  };
}
