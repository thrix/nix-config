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

    # Use the read-only environment secrets provider for this unit: the
    # default `encrypted` provider needs an OS keyring (org.freedesktop.secrets)
    # which is not available in a headless user session, and it would prompt
    # for a keyring password with no TTY. The secret is resolved by name from
    # TOOLHIVE_SECRET_unifi_password at `thv run` time — it stays out of argv.
    export TOOLHIVE_SECRETS_PROVIDER=environment
    export TOOLHIVE_SECRET_unifi_password="$password"

    # thv restart does NOT re-resolve secrets — full recreate required
    thv stop unifi-network-mcp 2>/dev/null || true
    thv rm unifi-network-mcp 2>/dev/null || true

    thv run \
      --name unifi-network-mcp \
      --transport stdio \
      --network host \
      --proxy-port ${toString cfg.proxyPort} \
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

    proxyPort = lib.mkOption {
      type = lib.types.port;
      default = 16244;
      description = ''
        Host port for the toolhive HTTP proxy. Pinned because toolhive picks a
        random port in 10000-65535 whenever the workload is created without
        --proxy-port, and this workload is recreated on every activation —
        client configs (mcp.json) would break on every switch. Note toolhive
        silently falls back to a random port if this one is already in use.
      '';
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
