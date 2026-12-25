{
  config,
  pkgs,
  lib,
  ...
}: let
  cfg = config.services.gardendevd;
in {
  options.services.udev = {
    packages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [];
      description = "Packages containing udev rules or hwdb entries";
    };

    extraRules = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Additional udev rules";
    };
  };

  options.services.gardendevd = {
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.gardendevd.override {
        kmod = pkgs.pkgsStatic.kmod;
        uaccessSupport = false;
      };
      defaultText = lib.literalExpression ''
        pkgs.gardendevd.override {
          kmod = pkgs.pkgsStatic.kmod;
          uaccessSupport = false;
        }
      '';
      description = "gardendevd package";
    };

    debug = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Enable debug logging";
    };

    extraArgs = lib.mkOption {
      type = with lib.types; listOf str;
      default = [];
      description = "Extra command-line arguments passed when starting the gardendevd daemon";
    };

    path = lib.mkOption {
      type = with lib.types; listOf path;
      default = [];
      description = "Packages added to gardendevd's runtime PATH (for commands invoked by udev rules)";
    };
  };

  config = lib.mkIf (config.services.deviceManager == "gardendevd") {
    environment.systemPackages = [cfg.package];

    services.gardendevd.extraArgs = [
      "-K"
      "-D"
      "3"
      "-v"
      (
        if cfg.debug
        then "debug"
        else "warning"
      )
    ];

    services.gardendevd.path = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.gnused
      pkgs.pkgsStatic.kmod
      pkgs.util-linux
    ];

    # gardendevd 付属ルール
    services.udev.packages = [cfg.package];

    # hwdb.bin の生成は現在開発版のみ
    #environment.etc."udev/hwdb.bin".source =
    #  pkgs.runCommand "gardendevd-hwdb.bin"
    #  {
    #    __structuredAttrs = true;
    #    preferLocalBuild = true;
    #    allowSubstitutes = false;
    #    packages = lib.unique config.services.udev.packages;
    #  }
    #  ''
    #    shopt -s nullglob
    #    mkdir -p root/etc/udev/hwdb.d
    #    for i in "''${packages[@]}"; do
    #      for j in "$i"/{etc,lib,var/lib}/udev/hwdb.d/*; do
    #        ln -s "$j" "root/etc/udev/hwdb.d/$(basename "$j")"
    #      done
    #    done
    #
    #    ${cfg.package}/bin/gardendev-hwdb update --root "$PWD/root"
    #    mv root/etc/udev/hwdb.bin "$out"
    #  '';

    # rules.d の生成
    environment.etc."udev/rules.d".source = let
      extraRulesPkg = pkgs.writeTextFile {
        name = "99-local-extra.rules";
        destination = "/lib/udev/rules.d/99-local-extra.rules";
        text = config.services.udev.extraRules;
      };
      allPackages = lib.unique (config.services.udev.packages ++ lib.optional (config.services.udev.extraRules != "") extraRulesPkg);
    in
      pkgs.runCommand "gardendevd-rules"
      {
        __structuredAttrs = true;
        preferLocalBuild = true;
        allowSubstitutes = false;
        packages = allPackages;
      }
      ''
        mkdir -p "$out"
        shopt -s nullglob

        for i in "''${packages[@]}"; do
          for j in "$i"/{etc,lib,var/lib}/udev/rules.d/*; do
            cat "$j" > "$out/$(basename "$j")"
          done
        done

        # gardendevd 自身のルールを最優先
        for j in ${cfg.package}/lib/udev/rules.d/*; do
          cat "$j" > "$out/$(basename "$j")"
        done

        for i in "$out"/*.rules; do
          substituteInPlace "$i" \
            --replace-quiet \"/sbin/modprobe \"${lib.getExe' pkgs.pkgsStatic.kmod "modprobe"} \
            --replace-quiet \"/sbin/mdadm \"${pkgs.mdadm}/sbin/mdadm \
            --replace-quiet \"/sbin/blkid \"${pkgs.util-linux}/sbin/blkid \
            --replace-quiet \"/bin/mount \"${pkgs.util-linux}/bin/mount \
            --replace-quiet /usr/bin/readlink ${pkgs.coreutils}/bin/readlink \
            --replace-quiet /usr/bin/cat ${pkgs.coreutils}/bin/cat \
            --replace-quiet /usr/bin/basename ${pkgs.coreutils}/bin/basename 2>/dev/null
        done
      '';

    system.s6-rc.services = {
      # 1. デーモン本体
      gardendevd = {
        type = "longrun";
        notification-fd = 3;
        run = ''
          #!/bin/sh
          [ -e /proc/sys/kernel/hotplug ] && echo "" > /proc/sys/kernel/hotplug 2>/dev/null || true

          export PATH="${lib.makeBinPath cfg.path}:$PATH"
          exec ${cfg.package}/bin/gardendevd ${lib.escapeShellArgs cfg.extraArgs}
        '';
      };

      # 2. コールドプラグ
      gardendevd-coldplug = {
        type = "oneshot";
        dependencies = ["gardendevd"];
        up = ''
          #!/bin/execlineb -P
          foreground { ${cfg.package}/bin/gardendevctl trigger -c add -t all }
          ${cfg.package}/bin/gardendevctl settle -t 30
        '';
      };
    };
  };
}
