{
  pkgs,
  lib,
  ndg,
  neetModules,
}: let
  testSystem = import ./ci/eval.nix {inherit pkgs lib neetModules;};

  osChecks = import ./ci/os.nix {inherit pkgs lib testSystem;};

  # 全チェック項目のリスト
  allChecks = builtins.attrValues osChecks;

  # サマリーレポート
  summaryReport = import ./ci/report.nix {
    inherit pkgs lib;
    checkList = allChecks;
  };

  optionsDoc = pkgs.nixosOptionsDoc {
    options = testSystem.options;
    #warningsAreErrors = false;
  };
in {
  checks =
    (builtins.mapAttrs (_name: v: v.path) osChecks)
    // {
      "report" = summaryReport;
    };

  docs = {
    optionsDoc = optionsDoc.optionsJSON;
    html =
      pkgs.runCommandLocal "neet-os-docs" {
        nativeBuildInputs = [ndg];
      } ''
        ndg html \
          --input-dir ${../docs} \
          --output-dir $out \
          --title "NEET_OS" \
          --module-options ${optionsDoc.optionsJSON}/share/doc/nixos/options.json
      '';
  };
}
