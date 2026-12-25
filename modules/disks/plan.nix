{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.disks;
  imp = config.impermanence;
  inherit (builtins) substring hashString attrNames elem;

  # ---- 識別子は eval 時に確定させる ----
  hash = seed: hashString "sha256" seed;
  mkUuid = seed: let
    h = hash seed;
  in "${substring 0 8 h}-${substring 8 4 h}-4${substring 12 3 h}-8${substring 15 3 h}-${substring 18 12 h}";
  mkVolumeId = seed: let
    h = lib.toUpper (substring 0 8 (hash seed));
  in "${substring 0 4 h}-${substring 4 4 h}";

  labelMax = {
    vfat = 11;
    ext4 = 16;
    btrfs = 255;
    swap = 15;
    luks = 255;
  };
  defaultTypeCode = {
    vfat = "ef00";
    ext4 = "8300";
    btrfs = "8300";
    swap = "8200";
    luks = "8309"; # Linux LUKS
  };

  alwaysNeeded = ["/" "/nix" "/nix/store" "/usr"] ++ lib.optional imp.enable imp.persistPath;
  neededFor = mp: explicit: reset:
    if explicit != null
    then explicit
    else reset || elem mp alwaysNeeded;

  # ---- 宣言 → 確定済みの値（再帰対応） ----
  resolveContent = seed: part: c: let
    isLuks = c.type == "luks";
    luksName =
      if isLuks
      then
        (
          if c.luksName != null
          then c.luksName
          else "crypt_${part.name}"
        )
      else null;
  in {
    inherit (c) type;
    label =
      if c.label != null
      then c.label
      else if isLuks
      then luksName
      else
        lib.substring 0 (labelMax.${c.type} or 255) (
          if c.type == "vfat"
          then lib.toUpper part.name
          else part.name
        );
    uuid =
      if c.uuid != null
      then c.uuid
      else if c.type == "vfat"
      then mkVolumeId seed
      else mkUuid seed;
    inherit (c) mountPoint;
    neededForBoot = c.neededForBoot or null;
    mountOptions = c.options;
    mkfsArgs = c.extraMkfsArgs;
    subvolumes = map (name: {
      inherit name;
      inherit (c.subvolumes.${name}) mountPoint options neededForBoot resetOnBoot keepOldRoots;
    }) (attrNames c.subvolumes);

    # LUKS 専用フィールド
    inherit luksName;
    inherit (c) keySecret;
    extraLuksArgs = c.extraLuksArgs or [];
    content =
      if isLuks && c.content != null
      then resolveContent "${seed}/inner" part c.content
      else null;
  };

  resolvePartition = diskName: p: let
    seed = "${diskName}/${p.name}";
  in {
    inherit (p) name size;
    typeCode =
      if p.typeCode != null
      then p.typeCode
      else if p.content != null
      then defaultTypeCode.${p.content.type}
      else "8300";
    guid =
      if p.guid != null
      then p.guid
      else mkUuid "${seed}/partition";
    content =
      if p.content == null
      then null
      else resolveContent seed p p.content;
  };

  diskNames = attrNames cfg.devices;

  resolvedDisks =
    map (name: {
      inherit name;
      inherit (cfg.devices.${name}) device;
      partitions = map (resolvePartition name) cfg.devices.${name}.partitions;
    })
    diskNames;

  # ---- 宣言 → boot.fileSystems 生成ヘルパー ----
  # content とデバイス文字列を受け取って FS エントリを返す（通常FSとLUKS内部FSで共用）
  makeFsEntries = device: c:
    if c == null || c.type == "swap"
    then []
    else if c.type == "btrfs" && c.subvolumes != []
    then
      lib.concatMap (sv:
        lib.optional (sv.mountPoint != null) {
          name = sv.mountPoint;
          value = {
            inherit device;
            fsType = "btrfs";
            options = ["subvol=${sv.name}"] ++ sv.options;
            neededForBoot = neededFor sv.mountPoint sv.neededForBoot (sv.resetOnBoot or false);
            inherit (sv) resetOnBoot keepOldRoots;
          };
        })
      c.subvolumes
    else
      lib.optional (c.mountPoint != null) {
        name = c.mountPoint;
        value = {
          inherit device;
          fsType = c.type;
          options = c.mountOptions;
          neededForBoot = neededFor c.mountPoint c.neededForBoot false;
        };
      };

  # パーティション1つ分の FS エントリを導出
  fsEntriesFor = rp: let
    c = rp.content;
  in
    if c == null
    then []
    # LUKS の場合: 内部 FS を UUID で参照（mdevd が /dev/disk/by-uuid/<inner> を作る）
    else if c.type == "luks"
    then
      if c.content != null
      then makeFsEntries "UUID=${c.content.uuid}" c.content
      else []
    # 通常 FS の場合: PARTUUID または UUID を参照
    else let
      device =
        if cfg.deviceReference == "partuuid"
        then "PARTUUID=${rp.guid}"
        else "UUID=${c.uuid}";
    in
      makeFsEntries device c;

  allEntries = lib.concatMap (d: lib.concatMap fsEntriesFor d.partitions) resolvedDisks;
  allMountPoints = map (e: e.name) allEntries;

  # ---- boot.initrd.luks.devices 自動導出 ----
  luksPartitions =
    lib.concatMap (
      d:
        lib.filter (p: p.content != null && p.content.type == "luks") d.partitions
    )
    resolvedDisks;

  luksDevices = lib.listToAttrs (map (p: let
      name = p.content.luksName;
    in {
      inherit name;
      value = {
        inherit name;
        device = "/dev/disk/by-partuuid/${p.guid}";
        keySecret = p.content.keySecret or null;
      };
    })
    luksPartitions);

  # ---- assertions 用 ----
  allPartitions = lib.concatMap (dname: map (p: {inherit dname p;}) cfg.devices.${dname}.partitions) diskNames;
  isBad = x: builtins.match "[0-9]+[KMGT]|100%" x.p.size == null;
  restNotLast = lib.concatMap (dname: let
    ps = cfg.devices.${dname}.partitions;
  in
    lib.filter (p: p.size == "100%") (lib.take ((lib.length ps) - 1) ps))
  diskNames;
  dupPartNames = lib.concatMap (dname: let
    names = map (p: p.name) cfg.devices.${dname}.partitions;
  in
    map (n: "${dname}/${n}") (lib.filter (n: lib.count (x: x == n) names > 1) (lib.unique names)))
  diskNames;
  withContent = lib.filter (x: x.p.content != null) allPartitions;
  badSubvolNames = lib.concatMap (x:
    lib.filter (n: n == "" || lib.hasInfix "/" n) (attrNames x.p.content.subvolumes))
  withContent;
  subvolOnNonBtrfs = lib.filter (x: x.p.content.type != "btrfs" && x.p.content.subvolumes != {}) withContent;
  mixedMount = lib.filter (x: x.p.content.type == "btrfs" && x.p.content.subvolumes != {} && x.p.content.mountPoint != null) withContent;
  swapMounted = lib.filter (x: x.p.content.type == "swap" && x.p.content.mountPoint != null) withContent;
  luksMounted = lib.filter (x: x.p.content.type == "luks" && x.p.content.mountPoint != null) withContent;
  resetWithoutMount = lib.concatMap (x:
    lib.filter (n: let sv = x.p.content.subvolumes.${n}; in sv.resetOnBoot && sv.mountPoint == null) (attrNames x.p.content.subvolumes))
  withContent;
  unstableDevices = lib.filter (d: d != null && !(lib.hasPrefix "/dev/disk/by-" d)) (map (n: cfg.devices.${n}.device) diskNames);

  diskTools = with pkgs; [gptfdisk dosfstools mtools btrfs-progs e2fsprogs util-linux cryptsetup coreutils findutils];

  diskPlan = pkgs.writeText "disk-plan.json" (builtins.toJSON {
    version = 1;
    disks = resolvedDisks;
  });
in {
  config = lib.mkIf (cfg.devices != {}) {
    assertions = [
      {
        assertion = cfg.package != null;
        message = "disks: Set disks.package to a package containing neet-disk.";
      }
      {
        assertion = lib.filter isBad allPartitions == [];
        message = "disks: size must be in the format 512M / 4G / 100%: ${toString (map (x: "${x.dname}/${x.p.name}=${x.p.size}") (lib.filter isBad allPartitions))}";
      }
      {
        assertion = restNotLast == [];
        message = "disks: size = \"100%\" can only be used on the last partition of each disk.";
      }
      {
        assertion = dupPartNames == [];
        message = "disks: Duplicate partition names: ${toString dupPartNames}";
      }
      {
        assertion = lib.filter (m: !(lib.hasPrefix "/" m)) allMountPoints == [];
        message = "disks: mountPoint must be an absolute path.";
      }
      {
        assertion = lib.filter (m: lib.count (x: x == m) allMountPoints > 1) (lib.unique allMountPoints) == [];
        message = "disks: Duplicate mountPoints: ${toString (lib.filter (m: lib.count (x: x == m) allMountPoints > 1) (lib.unique allMountPoints))}";
      }
      {
        assertion = badSubvolNames == [];
        message = "disks: subvolume names cannot be empty or contain '/': ${toString badSubvolNames}";
      }
      {
        assertion = subvolOnNonBtrfs == [];
        message = "disks: subvolumes can only be used with btrfs.";
      }
      {
        assertion = mixedMount == [];
        message = "disks: When using subvolumes on btrfs, set content.mountPoint to null and specify mountPoint on each subvolume instead.";
      }
      {
        assertion = swapMounted == [];
        message = "disks: mountPoint cannot be set on swap.";
      }
      {
        assertion = luksMounted == [];
        message = "disks: mountPoint cannot be set on LUKS itself; set it on the inner content instead.";
      }
      {
        assertion = resetWithoutMount == [];
        message = "disks: Subvolumes with resetOnBoot = true require a mountPoint: ${toString resetWithoutMount}";
      }
      {
        assertion = unstableDevices == [];
        message = "disks: device must use a stable path such as /dev/disk/by-id (/dev/sdX is not allowed). For VMs, etc., set device = null and pass --device: ${toString unstableDevices}";
      }
    ];

    # 手書きの boot.fileSystems で上書きできるよう、すべて mkDefault
    boot.fileSystems = lib.listToAttrs (map (e: {
        inherit (e) name;
        value = lib.mapAttrs (_: lib.mkDefault) e.value;
      })
      allEntries);

    # LUKS デバイス一覧を自動設定（手動での上書きも可能）
    boot.initrd.luks.devices = lib.mapAttrs (_: lib.mkDefault) luksDevices;

    system.build.diskPlan = diskPlan;

    # neet-disk format [--yes] [--force] [--disk NAME] [--device DEV]
    # neet-disk mount /mnt
    system.build.diskTool = pkgs.writeShellScriptBin "neet-disk" ''
      export PATH=${lib.makeBinPath diskTools}:$PATH
      cmd="''${1:?usage: neet-disk <format|mount> [args...]}"
      shift
      exec ${cfg.package}/bin/neet-disk "$cmd" ${diskPlan} "$@"
    '';
  };
}
