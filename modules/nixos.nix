{ llm-agents }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.hermes-webui;
  hermesAgent = llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.hermes-agent;
in
{
  options.services.hermes-webui = {
    enable = lib.mkEnableOption "Hermes WebUI system configuration (firewall, user lingering)";

    port = lib.mkOption {
      type = lib.types.port;
      default = 8787;
      description = ''
        TCP port to open in the firewall for the Hermes WebUI server.
        Must match the port configured in the Home Manager module.
      '';
    };

    user = lib.mkOption {
      type = lib.types.str;
      description = ''
        Username to enable lingering for.
        Lingering is required so that systemd user services (the WebUI and
        Gateway) start at boot and keep running after the user logs out.
      '';
    };

    enableGateway = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether to enable the Hermes Gateway user service.
        The gateway handles cron jobs and messaging platform integrations
        (Telegram, Discord, Slack, etc.).
      '';
    };

    agentPackage = lib.mkOption {
      type = lib.types.package;
      default = hermesAgent;
      defaultText = lib.literalExpression "llm-agents.packages.\\${pkgs.system}.hermes-agent";
      description = ''
        The hermes-agent package to use for the gateway service.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    networking.firewall.allowedTCPPorts = [ cfg.port ];
    users.users.${cfg.user}.linger = true;
  };
}
