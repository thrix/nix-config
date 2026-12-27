{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.unifiMCP;
  homeDir = config.home.homeDirectory;
  serviceDir = ".config/systemd/user";
  systemctl = "/usr/bin/systemctl --user";
  toolboxRun = "/usr/bin/toolbox run --container ${cfg.toolboxContainer}";

  startScript = pkgs.writeShellScript "unifi-mcp-start" ''
    set -euo pipefail

    password=$(sg ${cfg.onePassword.group} -c "op read '${cfg.onePassword.passwordRef}'" 2>/dev/null) || {
      echo "unifi-mcp: could not read password from 1Password — skipping"
      exit 0
    }
    [ -n "$password" ] || { echo "unifi-mcp: empty password — skipping"; exit 0; }

    printf '%s' "$password" | thv secret set unifi_password

    # thv restart does NOT re-resolve secrets — full recreate required
    thv stop unifi-network-mcp 2>/dev/null || true
    thv rm unifi-network-mcp 2>/dev/null || true

    thv run \
      --name unifi-network-mcp \
      --transport stdio \
      --network host \
      -e UNIFI_HOST=${cfg.host} \
      -e UNIFI_USERNAME=${cfg.username} \
      -e UNIFI_CONTROLLER_TYPE=${cfg.controllerType} \
      -e UNIFI_VERIFY_SSL=${lib.boolToString cfg.verifySsl} \
      --secret unifi_password,target=UNIFI_PASSWORD \
      ${cfg.image}
  '';

  serviceContent = ''
    [Unit]
    Description=UniFi Network MCP server (toolhive)
    After=network.target

    [Service]
    Type=oneshot
    Environment=HOME=${homeDir}
    ExecStart=${toolboxRun} ${startScript}
    KillMode=process

    [Install]
    WantedBy=default.target
  '';
in {
  options.unifiMCP = {
    enable = lib.mkEnableOption "UniFi Network MCP server via toolhive";

    host = lib.mkOption {
      type = lib.types.str;
      description = "UniFi controller IP or hostname.";
    };

    username = lib.mkOption {
      type = lib.types.str;
      default = "thrix";
      description = "UniFi OS local account username.";
    };

    image = lib.mkOption {
      type = lib.types.str;
      # Release 0.7.0, pinned by digest. Verified locally: no eval/exec/pickle,
      # no phone-home, OTEL opt-in only, connects only to the configured host.
      default = "ghcr.io/sirkirby/unifi-network-mcp@sha256:bcccef8e9006938c712df664980cbd3d9168549fd8c657150cfc90637983c752";
      description = "Pinned container image (release 0.7.0).";
    };

    controllerType = lib.mkOption {
      type = lib.types.enum ["auto" "proxy" "direct"];
      default = "proxy";
      description = "UniFi OS devices need 'proxy' (uses /proxy/network API paths).";
    };

    verifySsl = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Verify the controller TLS certificate (self-signed by default).";
    };

    toolboxContainer = lib.mkOption {
      type = lib.types.str;
      default = "nix";
      description = "Toolbox container the systemd unit runs the start script in.";
    };

    onePassword = {
      passwordRef = lib.mkOption {
        type = lib.types.str;
        description = "1Password reference URI for the UniFi OS local account password.";
      };
      group = lib.mkOption {
        type = lib.types.str;
        default = "onepassword-cli";
        description = "Unix group required for 1Password CLI integration.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    home.activation.unifiMCP = lib.hm.dag.entryAfter ["linkGeneration"] ''
      mkdir -p "${homeDir}/${serviceDir}"
      rm -f "${homeDir}/${serviceDir}/unifi-mcp.service"
      cat > "${homeDir}/${serviceDir}/unifi-mcp.service" << 'UNIT'
      ${serviceContent}
      UNIT
      ${systemctl} daemon-reload
      ${systemctl} enable unifi-mcp.service 2>/dev/null || true
      ${systemctl} restart unifi-mcp.service 2>/dev/null || true
    '';
  };
}
