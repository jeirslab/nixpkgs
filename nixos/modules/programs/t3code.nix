# Renders T3 Code's managed policy from Nix, so locked settings need a rebuild and the rest stay
# editable in the app. Keybindings, themes and client settings are per user: Home Manager's
# `programs.t3code` covers those. The server is `services.t3code`.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;

  cfg = config.programs.t3code;
  server = config.services.t3code;
  json = pkgs.formats.json { };
  t3 = lib.getExe' cfg.package "t3";

  settingsFor = locked: lib.mapAttrs (_: value: { inherit locked value; });
  overlap = lib.attrNames (builtins.intersectAttrs cfg.lockedSettings cfg.defaultSettings);

  featureFlags = lib.optionalAttrs (cfg.featureFlags != [ ]) {
    T3CODE_FEATURE_FLAGS = lib.concatStringsSep "," cfg.featureFlags;
  };

  policy = json.generate "t3code-policy.json" (
    {
      schemaVersion = 1;
      organization = cfg.managedBy;
      settings = settingsFor false cfg.defaultSettings // settingsFor true cfg.lockedSettings;
      inherit (cfg) limits;
    }
    // lib.optionalAttrs (cfg.supportUrl != null) { inherit (cfg) supportUrl; }
  );

  # T3 Code refuses to start on a policy it cannot enforce, so fail the rebuild instead.
  checkedPolicy = pkgs.runCommand "t3code-policy-checked.json" { } ''
    HOME=$TMPDIR ${t3} policy check ${policy}
    cp ${policy} $out
  '';
in
{
  options.programs.t3code = {
    enable = lib.mkEnableOption "T3 Code with settings managed by NixOS";

    package = mkOption {
      type = types.package;
      default = pkgs.t3code;
      defaultText = lib.literalExpression "pkgs.t3code";
      example = lib.literalExpression "pkgs.t3code.override { enableClaude = true; }";
      description = ''
        The T3 Code package, also the default for {option}`services.t3code.package`. It must be
        version 0.1.7 or newer, which reads managed policies.
      '';
    };

    lockedSettings = mkOption {
      type = types.attrsOf json.type;
      default = { };
      example = {
        enableAgentBrowserAccess = false;
        "storageCleanup.logsAfterDays" = 14;
      };
      description = ''
        Settings only a rebuild can change. T3 Code shows them as managed and refuses edits.

        Names are paths in {file}`settings.json`; {command}`t3 policy settings` lists them. Quote a
        path to lock one nested field. Locking a whole object also locks the fields left out, at
        their defaults. Values are world-readable in the Nix store, so never put secrets here.
      '';
    };

    defaultSettings = mkOption {
      type = types.attrsOf json.type;
      default = { };
      example.defaultRuntimeMode = "auto-accept-edits";
      description = ''
        Starting values that stay editable in T3 Code. A value the user saves wins over the one
        here. Names work as in {option}`programs.t3code.lockedSettings`.
      '';
    };

    limits = mkOption {
      type = types.submodule {
        freeformType = json.type;
        options.updates = mkOption {
          inherit (json) type;
          default.mode = "off";
          description = "Update policy. Off by default, because Nix updates the package.";
        };
      };
      default = { };
      example.telemetry = false;
      description = "Restrictions from the `limits` section of T3 Code's managed policy.";
    };

    featureFlags = mkOption {
      type = types.listOf (types.strMatching "[^,[:space:]]+");
      default = [ ];
      example = [ "secret_providers" ];
      description = ''
        Preview features to turn on, passed as `T3CODE_FEATURE_FLAGS` to the server and to login
        sessions, so the desktop app gets them too. Needs T3 Code 0.1.12 or newer, which ignores
        names it does not know. Values are world-readable, so never put secrets here.
      '';
    };

    managedBy = mkOption {
      type = types.nonEmptyStr;
      default = "NixOS (rebuild to change)";
      description = "Shown on locked settings as “Managed by …”.";
    };

    supportUrl = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "https://git.example.com/me/nixos-config";
      description = "Link shown with locked settings, such as where this configuration lives.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = overlap == [ ];
        message = "programs.t3code: ${lib.concatStringsSep ", " overlap} is in both lockedSettings and defaultSettings.";
      }
      {
        assertion = cfg.featureFlags == [ ] || lib.versionAtLeast (lib.getVersion cfg.package) "0.1.12";
        message = "programs.t3code.featureFlags needs T3 Code 0.1.12 or newer, but package is ${lib.getVersion cfg.package}.";
      }
    ];

    environment.systemPackages = [ cfg.package ];
    environment.etc."t3code/policy.json".source = checkedPolicy;
    environment.sessionVariables = featureFlags;

    services.t3code.package = lib.mkDefault cfg.package;

    systemd.user.services.t3code = lib.mkIf server.enable {
      # The server reads the policy only at startup.
      restartTriggers = [ checkedPolicy ];
      environment = featureFlags;
    };
  };
}
