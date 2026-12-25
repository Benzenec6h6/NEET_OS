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
          message = "${label} service '${n}': log.enable can only be used with longrun services.";
        })
        services)
      ++ (mapAttrsToList (n: _: {
          assertion = !(services ? "${n}-log");
          message = "${label} service '${n}-log' conflicts with the logger name for '${n}'.";
        })
        (filterAttrs (_: self.hasLog) services))
      ++ (mapAttrsToList (n: s: {
          assertion = s.type != "bundle" || (s.run == "" && s.up == "" && s.down == "" && s.dependencies == []);
          message = "${label} service '${n}': bundle services cannot define run/up/down/dependencies.";
        })
        services)
      ++ (mapAttrsToList (n: s: {
          assertion = s.type == "bundle" || s.contents == [];
          message = "${label} service '${n}': contents can only be used with type = \"bundle\".";
        })
        services)
      ++ (let
        bundleNames = unique (concatLists (mapAttrsToList (_: s: s.partOf) services));
      in
        map (b: {
          assertion = !(services ? ${b}) || services.${b}.type == "bundle";
          message = "${label}: partOf bundle '${b}' has the same name as a non-bundle service.";
        })
        bundleNames);

    sourceOf = {
      services,
      isUser ? false,
    }:
      import ./build-source.nix {
        inherit lib pkgs services isUser;
        s6lib = self;
      };

    # 差分検知用メタデータ。defHash は run/up/down/ログ設定などを全部含むストアパスのハッシュ
    extractMeta = _name: svc: {
      inherit (svc) type dependencies autoStart partOf contents loadSecrets envdirs format onSwitch;
    };

    mkMeta = {
      services,
      isUser ? false,
    }: let
      dirs = (self.sourceOf {inherit services isUser;}).dirs;
      defHash = name: svc: let
        parts =
          optional (dirs ? ${name}) dirs.${name}
          ++ optional (self.hasLog svc && dirs ? ${self.loggerName name}) dirs.${self.loggerName name};
      in
        builtins.hashString "sha256"
        (builtins.unsafeDiscardStringContext (concatMapStringsSep "\n" toString parts));
    in
      mapAttrs (name: svc: self.extractMeta name svc // {defHash = defHash name svc;}) services;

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
        s6-rc-compile $out ${(self.sourceOf {inherit services isUser;}).source}
      '';
  };
in
  self
