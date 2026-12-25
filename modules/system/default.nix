{
  config,
  pkgs,
  lib,
  ...
}: let
  stage2Init = config.system.build.stage2Init;
  kernelParamsStr = lib.concatStringsSep " " config.boot.kernelParams;

  gfx = config.hardware.graphics.enable or false;
  gfx32 = config.hardware.graphics.enable32Bit or false;
  hasS6 = config.system.build ? s6-rc-db;

  modprobeConf = config.system.build.modprobeConfigFile or null;
  cpu = config.hardware.cpu;

  ucodePackages =
    lib.optional cpu.amd.updateMicrocode cpu.amd.microcodePackage
    ++ lib.optional cpu.intel.updateMicrocode cpu.intel.microcodePackage;

  stage1Plan = config.system.build.stage1MountPlan or null;
  stage2Plan = config.system.build.stage2MountPlan or null;

  comp = impact: label: value: {inherit impact label value;};

  coreJson = pkgs.writeText "neet.json" (builtins.toJSON {
    schema = 3;
    bootComponents =
      {
        kernel = comp "reboot" "Kernel updated" "${config.system.build.kernel}";
        modules = comp "reboot" "Kernel modules updated" "${config.system.modulesTree}";
        firmware = comp "reboot" "Hardware firmware updated" "${config.hardware.firmware}";
        kernelParams = comp "reboot" "Kernel command-line parameters changed" kernelParamsStr;
        microcode = comp "reboot" "CPU microcode updated" (lib.concatStringsSep " " (map toString ucodePackages));
      }
      // lib.optionalAttrs (stage1Plan != null) {
        stage1Plan = comp "reboot" "Stage 1 (initrd) mount plan changed" "${stage1Plan}";
      }
      // lib.optionalAttrs (stage2Plan != null) {
        stage2Plan = comp "reboot" "Filesystem / storage mount plan changed" "${stage2Plan}";
      }
      // lib.optionalAttrs (modprobeConf != null) {
        modprobe = comp "reboot" "Modprobe configuration changed" "${modprobeConf}";
      }
      // lib.optionalAttrs (gfx && (config.hardware.nvidia.enable or false)) {
        graphics = comp "reboot" "Graphics drivers updated" "${config.system.build.graphicsDrivers}";
      };
  });

  # stage2 / initrd / UKI に依存してはいけない(循環するため)
  core = pkgs.runCommand "neet-os-core" {} ''
    mkdir -p $out
    ln -s ${config.system.etc.package} $out/etc
    ln -s ${config.system.path} $out/system-path
    ln -s ${config.system.modulesTree} $out/modules
    ln -s ${config.hardware.firmware} $out/firmware
    ln -s system-path $out/sw
    ${lib.optionalString hasS6 "ln -s ${config.system.build.s6-rc-db} $out/s6-rc"}
    ${lib.optionalString gfx "ln -s ${config.system.build.graphicsDrivers} $out/graphics-drivers"}
    ${lib.optionalString gfx32 "ln -s ${config.system.build.graphicsDrivers32} $out/graphics-drivers-32bit"}
    cp ${coreJson} $out/neet.json
  '';

  toplevel =
    pkgs.runCommand "neet-os-toplevel" {
      nativeBuildInputs = [pkgs.bash];

      # スクリプトに渡す環境変数
      core = core;
      stage2Init = stage2Init;
      systemPath = config.system.path;
      etc = config.system.etc.package;
      installBootLoader = "${config.system.build.installBootLoader}";

      graphicsDrivers = lib.optionalString (config.hardware.graphics.enable or false) config.system.build.graphicsDrivers;
      graphicsDrivers32 = lib.optionalString (config.hardware.graphics.enable32Bit or false) config.system.build.graphicsDrivers32;

      kernel = config.system.build.kernel;
      initrd = config.system.build.initrd;
      kernelParams = kernelParamsStr;

      bootspecWrite = "${config.system.build.bootspecWrite}/bin/bootspec-write";
      hostSystem = pkgs.stdenv.hostPlatform.system;
      kernelVersion = config.boot.kernelPackages.kernel.modDirVersion;

      # UKI が有効ならパスを渡し、無効なら空文字
      uki = lib.optionalString (config.boot.uki.enable or false) "${config.system.build.uki}";
      ukiManifest = lib.optionalString (config.boot.uki.enable or false) "${config.system.build.ukiManifest}";

      passthru = {
        inherit stage2Init core;
        systemPath = config.system.path;
        etc = config.system.etc.package;
      };
    } ''
      bash ${./build-toplevel.sh}
    '';
in {
  imports = [
    ./assertions.nix
    ./cgroups.nix
    ./etc.nix
    ./inieet.nix
    ./users.nix
    ./environment.nix
    ./locale.nix
    ./shells.nix
    ./state.nix
    ./time.nix
  ];

  options = {
    system.build = lib.mkOption {
      type = lib.types.lazyAttrsOf lib.types.raw;
      default = {};
      description = "Attribute set holding system-wide build artifacts";
    };
  };

  config = {
    system.build.toplevel = config.system.withAssertions toplevel;
    system.build.core = core;
  };
}
