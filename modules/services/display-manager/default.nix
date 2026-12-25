{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.services.displayManager;

  sessionBins = pkgs.linkFarm "neet-sessions" (
    mapAttrs (name: s:
      pkgs.writeShellScript "neet-session-${name}" ''
        export XDG_CURRENT_DESKTOP=${escapeShellArg (concatStringsSep ":" s.desktopNames)}
        exec ${s.command}
      '')
    cfg.sessions
  );

  # lemurs は Exec を直接実行するのでランナーを明示する。
  # greetd(tuigreet) は --session-wrapper が前置されるのでセッション名だけ渡す。
  sessionExec = name:
    if cfg.provider == "lemurs"
    then "${getExe cfg.sessionWrapper} ${name}"
    else name;

  sessionFiles = pkgs.symlinkJoin {
    name = "neet-wayland-sessions";
    paths = mapAttrsToList (name: s:
      pkgs.writeTextDir "share/wayland-sessions/${name}.desktop" ''
        [Desktop Entry]
        Name=${s.displayName}
        Comment=${s.comment}
        Exec=${sessionExec name}
        Type=Application
        DesktopNames=${concatStringsSep ";" s.desktopNames}
      '')
    cfg.sessions;
  };

  userSessionRunner = pkgs.writeShellApplication {
    name = "neet-user-session";
    runtimeInputs = with pkgs; [s6 s6-rc coreutils util-linux];
    text = ''
      export SESSIONS_DIR=${sessionBins}
      export DEFAULT_SESSION=${escapeShellArg cfg.defaultSession}
      ${builtins.readFile ./user-session.sh}
    '';
  };

  # WM起動後(exec-once等)に呼ばれ、環境をenvdirへ書き出して graphical-session を起動する。
  # WM固有の変数名は引数で受け取る (例: HYPRLAND_INSTANCE_SIGNATURE)
  sessionReady = pkgs.writeShellApplication {
    name = "neet-session-ready";
    runtimeInputs = with pkgs; [s6-rc coreutils];
    text = ''
      envdir="''${XDG_RUNTIME_DIR:?}/env"
      mkdir -p "$envdir"
      for v in WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XDG_SESSION_TYPE \
               DBUS_SESSION_BUS_ADDRESS "$@"; do
        if [ -n "''${!v-}" ]; then
          printf %s "''${!v}" > "$envdir/$v"
        fi
      done

      # ★ D-Bus セッションバスにも環境変数を共有しておく (portal 等の即死防止)
      ${pkgs.dbus}/bin/dbus-update-activation-environment WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XDG_SESSION_TYPE

      exec s6-rc -l "''${S6_LIVE_DIR:?}" -u change graphical-session
    '';
  };

  pamText = ''
    # ─── Auth スタック ───
    # 1. まず pam_unix でユーザーにパスワードを入力させ、PAM_AUTHTOK にセットする
    auth      required    ${pkgs.pam}/lib/security/pam_unix.so nullok
    # 2. その直後に pam_oo7 がセットされたパスワードをコピー（stash）する
    auth      optional    ${config.neet.security.oo7.pamPackage}/lib/security/pam_oo7.so

    # ─── Account スタック ───
    account   required    ${pkgs.pam}/lib/security/pam_unix.so

    # ─── Password スタック ───
    password  required    ${pkgs.pam}/lib/security/pam_unix.so sha512 shadow nullok
    password  optional    ${config.neet.security.oo7.pamPackage}/lib/security/pam_oo7.so

    # ─── Session スタック ───
    session   required    ${pkgs.pam}/lib/security/pam_env.so
    session   optional    ${pkgs.pam}/lib/security/pam_loginuid.so
    session   required    ${pkgs.pam}/lib/security/pam_unix.so

    ${optionalString config.services.sessiond.enable
      "session   optional    ${config.services.sessiond.package}/lib/security/pam_sessiond.so"}

    session   optional    ${config.neet.security.oo7.pamPackage}/lib/security/pam_oo7.so auto_start
  '';

  defaultVtTty =
    if (config.boot ? vt && config.boot.vt.consoles != [])
    then builtins.head config.boot.vt.consoles
    else 1;
in {
  imports = [
    ./greetd.nix
    ./lemurs.nix
  ];

  options.services.displayManager = {
    enable = mkEnableOption "Display Manager";

    sessions = mkOption {
      type = types.attrsOf (types.submodule ({name, ...}: {
        options = {
          command = mkOption {
            type = types.str;
            description = "Command line to launch the session";
          };
          displayName = mkOption {
            type = types.str;
            default = name;
            description = "Name shown in the display manager's session selector";
          };
          comment = mkOption {
            type = types.str;
            default = "";
            description = "Comment field for the .desktop entry";
          };
          desktopNames = mkOption {
            type = types.listOf types.str;
            default = [name];
            description = "Name used for XDG_CURRENT_DESKTOP and DesktopNames";
          };
        };
      }));
      default = {};
      description = "Available graphical sessions registered on the system (Wayland only; use XWayland if X11 is needed)";
    };

    provider = mkOption {
      type = types.enum ["greetd" "lemurs"];
      default = "lemurs";
      description = "Display manager implementation to use";
    };

    defaultSession = mkOption {
      type = types.str;
      default = "hyprland";
      example = "hyprland";
      description = "Session name selected and launched by default";
    };

    tty = mkOption {
      type = types.int;
      default = defaultVtTty;
      description = "Virtual terminal (VT/TTY) number used by the display manager";
    };

    sessionWrapper = mkOption {
      type = types.package;
      default = userSessionRunner;
      description = "Session runner executed on user login (requires meta.mainProgram, referenced via getExe)";
    };

    sessionReady = mkOption {
      type = types.package;
      default = sessionReady;
      readOnly = true;
      description = "Helper called after WM startup to launch graphical-session, taking WM-specific env var names";
    };

    sessionDir = mkOption {
      type = types.str;
      default = "/run/current-system/system-path/share/wayland-sessions";
      internal = true;
      description = "System path aggregating Wayland session (.desktop) entries";
    };
  };

  config = mkIf cfg.enable {
    # ─── display-manager バンドルの定義 ───
    system.s6-rc.services.display-manager = {
      type = "bundle";
      onSwitch = "never";
      # cfg.provider に応じて起動するサービスを contents で切り替える
      contents =
        {
          greetd = ["greetd"];
          lemurs = ["lemurs"];
        }.${
          cfg.provider
        };
    };

    assertions = [
      {
        assertion = cfg.sessions ? ${cfg.defaultSession};
        message = "displayManager: defaultSession '${cfg.defaultSession}' does not match any enabled session.";
      }
    ];

    environment.systemPackages = [(hiPrio sessionFiles)];
    environment.pathsToLink = ["/share/wayland-sessions"];

    neet.security.pam.services = {
      greetd.text = mkIf (cfg.provider == "greetd") pamText;
      lemurs.text = mkIf (cfg.provider == "lemurs") pamText;
    };

    services.dbus.enable = true;
  };
}
