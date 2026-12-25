{
  config,
  pkgs,
  lib,
  ...
}: {
  options.xdg.icons.enable = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = "Whether to enable XDG icon theme support (links to /share/icons and /share/pixmaps, and hicolor-icon-theme)";
  };

  config = lib.mkIf config.xdg.icons.enable {
    environment.pathsToLink = [
      "/share/icons"
      "/share/pixmaps"
    ];

    environment.systemPackages = [pkgs.hicolor-icon-theme];
  };
}
