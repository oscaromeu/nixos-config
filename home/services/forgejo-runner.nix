{
  pkgs,
  config,
  lib,
  ...
}:
let

  workDir = "${config.xdg.stateHome}/forgejo-runner";

  instance = "http://10.69.1.32:3000";

  # The job container inherits docker's resolver, which does not know the
  # names served inside the lab; without this the token endpoint forgejo
  # hands to a workflow fails to resolve.
  resolver = "10.69.1.122";

  settings = (pkgs.formats.yaml { }).generate "forgejo-runner.yaml" {
    runner = {
      file = "${workDir}/.runner";
      capacity = 1;
      timeout = "1h";
      labels = [ "ubuntu-latest:docker://ghcr.io/catthehacker/ubuntu:act-22.04" ];
    };
    cache.enabled = true;
    container = {
      docker_host = "automount";
      options = "--dns ${resolver}";
    };
  };

  runner = lib.getExe pkgs.forgejo-runner;

  setup = pkgs.writeShellScript "forgejo-runner-setup" ''
    mkdir -p ${workDir}
    [ -s ${workDir}/.runner ] || ${runner} create-runner-file \
      --instance ${instance} \
      --secret "$(cat ${config.sops.secrets."forgejo-runner-secret".path})" \
      --name rebost
  '';

in
{
  systemd.user.services.forgejo-runner = {
    Unit = {
      Description = "Forgejo Actions runner";
      Wants = [ "forgejo.service" ];
      After = [ "forgejo.service" ];
    };

    Service = {
      StateDirectory = "forgejo-runner";
      StateDirectoryMode = "0700";
      WorkingDirectory = workDir;
      ExecStartPre = "${setup}";
      ExecStart = "${runner} daemon --config ${settings}";
      Restart = "on-failure";
      RestartSec = 5;
    };

    Install.WantedBy = [ "default.target" ];
  };
}
