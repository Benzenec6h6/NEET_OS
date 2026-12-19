{
  config,
  pkgs,
  lib,
  ...
}: let
  cfg = config.boot.uki;

  # アーキテクチャに応じた Stub ファイル名を決定
  efiArch =
    if pkgs.stdenv.hostPlatform.isx86_64
    then "x64"
    else if pkgs.stdenv.hostPlatform.isAarch64
    then "aa64"
    else if pkgs.stdenv.hostPlatform.isx86_32
    then "ia32"
    else throw "Unsupported architecture for UKI";

  stubPath = "${pkgs.systemd}/lib/systemd/boot/efi/linux${efiArch}.efi.stub";
  cmdlineText = toString config.boot.kernelParams;

  inieet = pkgs.callPackage ../../../pkgs/inieet {};

  osReleaseFile = pkgs.writeText "os-release" ''
    NAME="NEET OS"
    ID=neet-os
    PRETTY_NAME="NEET OS"
  '';

  cmdlineFile = pkgs.runCommand "uki-cmdline" {} ''
    printf '%s\0' ${lib.escapeShellArg cmdlineText} > "$out"
  '';

  sbatFile =
    pkgs.runCommand "uki-sbat" {
      nativeBuildInputs = [pkgs.binutils];
    } ''
      objcopy -O binary --only-section=.sbat "${stubPath}" "$out"
    '';

  ukiBinary =
    pkgs.runCommand "neet-os-uki.efi" {
      nativeBuildInputs = [inieet.neetUki];
    } ''
      neet-uki \
        --stub "${stubPath}" \
        --osrel "${osReleaseFile}" \
        --cmdline-file "${cmdlineFile}" \
        --initrd "${config.system.build.initrd}/initrd" \
        --linux "${config.boot.kernelPackages.kernel}/bzImage" \
        --out "$out"
    '';

  ukiManifest = pkgs.writeText "uki-manifest.json" (builtins.toJSON {
    stub = stubPath;
    linux = "${config.boot.kernelPackages.kernel}/bzImage";
    initrd = "${config.system.build.initrd}/initrd";
    cmdline = "${cmdlineFile}";
    osrel = "${osReleaseFile}";
    sbat = "${sbatFile}";
    uki = "${ukiBinary}";
  });
in {
  options.boot.uki = {
    enable = lib.mkEnableOption "Unified Kernel Image for NEET OS";
  };

  config = lib.mkIf cfg.enable {
    system.build.uki = ukiBinary;
    system.build.ukiManifest = ukiManifest;
  };
}
