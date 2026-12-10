# s6-rc 周りの共通ヘルパー。
# default.nix / user.nix / build-source.nix から import して使う。
{
  lib,
  pkgs,
}:
with lib; let
  self = {
    # サービスオプション (service-options.nix) をまとめて公開
    serviceOpts = import ./service-options.nix {inherit lib pkgs;};

    # システム用: `services` オプションの定義
    mkServicesOption = description:
      mkOption {
        type = types.attrsOf (types.submodule (self.serviceOpts {}));
        default = {};
        inherit description;
      };

    # ユーザー用: ユーザー名とホームを注入した `services` オプション
    mkUserServicesOption = username: home: description:
      mkOption {
        type = types.attrsOf (types.submodule (self.serviceOpts {
          isUser = true;
          inherit username home;
        }));
        default = {};
        inherit description;
      };

    # ---- 命名規則 (logger / pipeline) ----
    hasLog = svc: svc.type == "longrun" && (svc.log.enable || svc.logRun != null);
    loggerName = name: "${name}-log";
    pipelineName = name: "${name}-pipeline";

    entryName = name: svc:
      if self.hasLog svc
      then self.pipelineName name
      else name;

    # ---- バリデーション (default.nix / user.nix 共用) ----
    mkAssertions = label: services:
      (mapAttrsToList (n: s: {
          assertion = !(s.log.enable && s.type != "longrun");
          message = "${label} service '${n}': log.enable は longrun でのみ使えます";
        })
        services)
      ++ (mapAttrsToList (n: _: {
          assertion = !(services ? "${n}-log");
          message = "${label} service '${n}-log' は '${n}' のロガー名と衝突します";
        })
        (filterAttrs (_: self.hasLog) services))
      ++ (mapAttrsToList (n: s: {
          assertion = s.type != "bundle" || (s.run == "" && s.up == "" && s.down == "" && s.dependencies == []);
          message = "${label} service '${n}': bundle には run/up/down/dependencies を書けません";
        })
        services)
      ++ (mapAttrsToList (n: s: {
          assertion = s.type == "bundle" || s.contents == [];
          message = "${label} service '${n}': contents は type = \"bundle\" でのみ使えます";
        })
        services)
      ++ (let
        bundleNames = unique (concatLists (mapAttrsToList (_: s: s.partOf) services));
      in
        map (b: {
          assertion = !(services ? ${b}) || services.${b}.type == "bundle";
          message = "${label}: partOf のバンドル '${b}' が、バンドル以外のサービスと同名です";
        })
        bundleNames);

    # ---- 差分検知用メタデータ ----
    scriptHash = svc:
      if svc.type == "longrun"
      then builtins.hashString "sha256" svc.run
      else if svc.type == "oneshot"
      then builtins.hashString "sha256" "${svc.format}\n${svc.up}\n${svc.down}"
      else null;

    extractMeta = _name: svc: {
      inherit (svc) type dependencies autoStart partOf loadSecrets envdirs format;
      notificationFd = svc.notification-fd;
      scriptHash = self.scriptHash svc;
    };

    # ---- ソース組み立て + s6-rc-compile ----
    buildDb = name: services:
      self.buildDb' {
        inherit name services;
        isUser = false;
      };

    buildUserDb = name: services:
      self.buildDb' {
        inherit name services;
        isUser = true;
      };

    buildDb' = {
      name,
      services,
      isUser ? false,
    }:
      pkgs.runCommand "s6-rc-db-${name}" {
        nativeBuildInputs = [pkgs.s6-rc];
      } ''
        s6-rc-compile $out ${import ./build-source.nix {
          inherit lib pkgs services isUser;
          s6lib = self;
        }}
      '';
  };
in
  self
