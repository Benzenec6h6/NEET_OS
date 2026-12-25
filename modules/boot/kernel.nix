{
  config,
  pkgs,
  lib,
  ...
}: {
  options = {
    boot.kernelPackages = lib.mkOption {
      default = pkgs.linuxPackages;
      defaultText = lib.literalExpression "pkgs.linuxPackages";
      type = lib.types.raw;
      description = "Kernel package to use (typically latest LTS or similar)";
    };

    boot.kernelParams = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "Kernel parameters";
    };

    boot.kernelModules = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "Kernel modules to auto-load in Stage 2";
    };

    boot.extraModulePackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [];
      description = "External kernel module packages to include in the kernel tree (e.g. nvidia)";
    };

    system.modulesTree = lib.mkOption {
      type = lib.types.path;
      internal = true;
    };
  };

  config = {
    # カーネル本体と追加モジュールを1つのツリーにまとめる
    system.modulesTree = pkgs.aggregateModules (
      [(lib.getOutput "modules" config.boot.kernelPackages.kernel)]
      ++ config.boot.extraModulePackages
    );

    environment.systemPackages = [pkgs.pkgsStatic.kmod];

    environment.etc."modules.conf".text =
      (lib.concatStringsSep "\n" config.boot.kernelModules) + "\n";

    boot.kernelParams = let
      vtParams = lib.optionals config.boot.vt.enable (
        map (n: "console=tty${toString n}") config.boot.vt.consoles
      );
      serialParams = lib.optional config.boot.serial.enable "console=${config.boot.serial.device},${toString config.boot.serial.speed}";
    in
      (
        if config.boot.primaryConsole == "serial"
        then vtParams ++ serialParams
        else serialParams ++ vtParams
      )
      ++ ["panic=10"];

    # 標準でロードしておくべきモジュール
    boot.kernelModules = ["loop" "atkbd"];

    boot.initrd.availableKernelModules =
      [
        # SATA/PATA
        "ahci"
        "sata_nv"
        "sata_via"
        "sata_sis"
        "sata_uli"
        "ata_piix"
        "pata_marvell"

        # NVMe
        "nvme"

        # SCSI（SATAディスクやUSBストレージの認識に必須）
        "sd_mod"
        "sr_mod"

        # SDカード / eMMC
        "mmc_block"

        # USB ホストコントローラ（USB 1.1 / 2.0 / 3.x）
        "uhci_hcd"
        "ehci_hcd"
        "ehci_pci"
        "ohci_hcd"
        "ohci_pci"
        "xhci_hcd"
        "xhci_pci"

        # キーボード・入力デバイス
        "uas"
        "usb_storage"
        "usbhid"
        "hid_generic"
        "hid_lenovo"
        "hid_apple"
        "hid_roccat"
        "hid_logitech_hidpp"
        "hid_logitech_dj"
        "hid_microsoft"
        "hid_cherry"
        "hid_corsair"
      ]
      ++ lib.optionals pkgs.stdenv.hostPlatform.isx86 [
        # x86 のキーボード / RTC
        "pcips2"
        "atkbd"
        "i8042"
        "rtc_cmos"
      ];
  };
}
