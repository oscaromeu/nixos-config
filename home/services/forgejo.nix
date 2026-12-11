{
  pkgs,
  config,
  lib,
  profile,
  ...
}:
let

  workDir = "${config.xdg.stateHome}/forgejo";
  pgSocket = "${config.xdg.stateHome}/postgres"; # keep in sync with postgres.nix

  host = "10.69.1.32";

  settings = (pkgs.formats.iniWithGlobalSection { }).generate "app.ini" {
    globalSection = {
      APP_NAME = "rebost";
      RUN_MODE = "prod";
      WORK_PATH = workDir;
    };

    sections = {
      server = {
        DOMAIN = host;
        ROOT_URL = "http://${host}:3000/";
        HTTP_ADDR = "0.0.0.0";
        HTTP_PORT = 3000;
        APP_DATA_PATH = "${workDir}/data";
        START_SSH_SERVER = true;
        SSH_DOMAIN = host;
        SSH_PORT = 2222;
        SSH_LISTEN_PORT = 2222;
      };

      database = {
        DB_TYPE = "postgres";
        HOST = pgSocket;
        NAME = "forgejo";
        USER = "forgejo";
        SSL_MODE = "disable"; #  WORKOUT! pending to enable TLS on the socket, see postgres.nix
      };

      cache = {
        ADAPTER = "redis";
        HOST = "redis://127.0.0.1:6379/0";
      };
      session = {
        PROVIDER = "redis";
        PROVIDER_CONFIG = "redis://127.0.0.1:6379/1";
      };

      # The secrets are generated on the machine at first start,
      # so the app.ini in the store never holds one.
      security = {
        INSTALL_LOCK = true;
        SECRET_KEY_URI = "file:${workDir}/secret_key";
        INTERNAL_TOKEN_URI = "file:${workDir}/internal_token";
      };

      # Without the URI forgejo generates one and tries to save it back into
      # app.ini — read-only in the store, so it crash-loops.
      oauth2.JWT_SECRET_URI = "file:${workDir}/oauth2_jwt_secret";

      # Single-user instance: accounts come from `forgejo admin user create`.
      service.DISABLE_REGISTRATION = true;

      repository = {
        ENABLE_PUSH_CREATE_USER = true;
        DEFAULT_PRIVATE = "private";
      };

      log.MODE = "console";

      actions.ENABLED = true;
    };
  };

  setup = pkgs.writeShellScript "forgejo-setup" ''
    mkdir -p ${workDir}/data
    umask 077
    [ -s ${workDir}/secret_key ] ||
      ${forgejo} generate secret SECRET_KEY > ${workDir}/secret_key
    [ -s ${workDir}/internal_token ] ||
      ${forgejo} generate secret INTERNAL_TOKEN > ${workDir}/internal_token
    [ -s ${workDir}/oauth2_jwt_secret ] ||
      ${forgejo} generate secret JWT_SECRET > ${workDir}/oauth2_jwt_secret
    ${pg}/bin/psql -h ${pgSocket} -d postgres -tAc \
      "select 1 from pg_roles where rolname = 'forgejo'" | grep -qx 1 ||
      ${pg}/bin/createuser -h ${pgSocket} forgejo
    ${pg}/bin/psql -h ${pgSocket} -d postgres -tAc \
      "select 1 from pg_database where datname = 'forgejo'" | grep -qx 1 ||
      ${pg}/bin/createdb -h ${pgSocket} -O forgejo forgejo
    # The admin commands assume the schema exists; on a fresh database
    # nothing has created it yet.
    ${forgejo} --config "$RUNTIME_DIRECTORY/app.ini" migrate
    # First login asks to change it, so the file only matters once. The email
    # is a placeholder: the repo is public and there is no mailer anyway.
    # Declarative runner registration: same secret as forgejo-runner.nix.
    # Guarded so a fresh install before its rekey still boots.
    if [ -s ${config.sops.secrets."forgejo-runner-secret".path} ]; then
      ${forgejo} forgejo-cli actions register --config "$RUNTIME_DIRECTORY/app.ini" --keep-labels \
        --name rebost --secret-file ${config.sops.secrets."forgejo-runner-secret".path}
    fi
    if ! ${forgejo} --config "$RUNTIME_DIRECTORY/app.ini" admin user list | grep -qw ${user}; then
      ${forgejo} generate secret SECRET_KEY > ${workDir}/admin_password
      ${forgejo} --config "$RUNTIME_DIRECTORY/app.ini" admin user create \
        --admin --username ${user} --email ${user}@rebost.lan \
        --password "$(cat ${workDir}/admin_password)"
    fi
  '';

  # The web API is the only writer of user ssh keys (the CLI has no key
  # command), so this runs after the server is up. The common case — key
  # already registered — is a single psql query, no tokens involved.
  ensureKeys = pkgs.writeShellScript "forgejo-ensure-keys" ''
    for i in $(seq 1 30); do
      ${pkgs.curl}/bin/curl -sf -o /dev/null http://localhost:3000/api/healthz && break
      sleep 1
    done
    ${lib.concatStrings (
      lib.imap1 (i: key: ''
        blob='${builtins.elemAt (lib.splitString " " key) 1}'
        if ! ${pg}/bin/psql -h ${pgSocket} -d forgejo -tAc \
            "select 1 from public_key where content like '%'||'$blob'||'%'" | grep -qx 1; then
          ${pg}/bin/psql -h ${pgSocket} -d forgejo -c \
            "delete from access_token where name = 'nix-ensure-keys'" >/dev/null
          token=$(${forgejo} --config "$RUNTIME_DIRECTORY/app.ini" admin user generate-access-token \
            --username ${user} --token-name nix-ensure-keys --scopes write:user --raw | tail -1 | tr -d '[:space:]')
          ${pkgs.curl}/bin/curl -sf -X POST http://localhost:3000/api/v1/user/keys \
            -H "Authorization: token $token" -H "Content-Type: application/json" \
            -d '{"title":"nix-${toString i}","key":"${key}"}' >/dev/null ||
            echo "ensure-keys: failed to register key ${toString i}" >&2
          ${pg}/bin/psql -h ${pgSocket} -d forgejo -c \
            "delete from access_token where name = 'nix-ensure-keys'" >/dev/null
        fi
      '') profile.sshKeys
    )}
    exit 0
  '';

  # forgejo reads nothing but the app.ini it is handed, so the public
  # domain — which stays out of this repo — has to be in that file before
  # the server starts. Same shape as zot.nix: sops drops a fragment and
  # this overlays it, duplicate keys resolving to the last one seen. A
  # fresh install before its rekey still boots on the store's defaults.
  mergeConfig = pkgs.writeShellScript "forgejo-merge-config" ''
    ${pkgs.coreutils}/bin/install -m 0600 ${settings} "$RUNTIME_DIRECTORY/app.ini"
    frag=${config.xdg.configHome}/forgejo/app-fragment.ini
    if [ -s "$frag" ]; then
      ${pkgs.coreutils}/bin/cat "$frag" >> "$RUNTIME_DIRECTORY/app.ini"
    fi
  '';

  forgejo = "${pkgs.forgejo}/bin/forgejo";
  user = config.home.username;

  pg = pkgs.postgresql_17;

in
{
  home.packages = [ pkgs.forgejo ];

  systemd.user.services.forgejo = {
    Unit = {
      Description = "Forgejo";
      # postgres is Type=notify, so After here means it accepts connections.
      Wants = [
        "postgres.service"
        "valkey.service"
        "network-online.target"
        "sops-nix.service"
      ];
      After = [
        "postgres.service"
        "valkey.service"
        "network-online.target"
        "sops-nix.service"
      ];
    };

    Service = {
      StateDirectory = "forgejo";
      StateDirectoryMode = "0700";
      RuntimeDirectory = "forgejo";
      RuntimeDirectoryMode = "0700";
      Environment = [ "FORGEJO_WORK_DIR=${workDir}" ];
      ExecStartPre = [
        "${mergeConfig}"
        "${setup}"
      ];
      ExecStart = "${forgejo} web --config %t/forgejo/app.ini";
      Restart = "on-failure";
      RestartSec = 5;
    }
    // lib.optionalAttrs (profile.sshKeys != [ ]) { ExecStartPost = "${ensureKeys}"; };

    Install.WantedBy = [ "default.target" ];
  };
}
