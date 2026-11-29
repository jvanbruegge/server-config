{ lib, pkgs, domain, config, ... }:
let
  romm' = pkgs.romm.overrideAttrs (final: {
    installPhase = ''
      runHook preInstall

      mkdir -p $out/share/romm
      cp -r backend $out/share/romm/backend
      ln -s ${final.passthru.frontend} $out/share/romm/frontend
      # njs handler for the internal /decode endpoint of upstream's nginx setup
      cp docker/nginx/js/decode.js $out/share/romm/decode.js

      wrap() {
        makeWrapper "$1" "$out/bin/$2" \
          --chdir $out/share/romm/backend \
          --set PYTHONPATH $out/share/romm/backend \
          --prefix PATH : ${lib.makeBinPath [ pkgs.p7zip ]} \
          "''${@:3}"
      }

      wrap ${final.passthru.pythonEnv}/bin/alembic romm-migrate --add-flags "upgrade head"

      wrap ${final.passthru.pythonEnv}/bin/python romm-startup --add-flags "startup.py"

      # forwarded-allow-ips is left to gunicorn's FORWARDED_ALLOW_IPS handling
      # (default 127.0.0.1) rather than upstream's container-only "*".
      wrap ${final.passthru.pythonEnv}/bin/gunicorn romm --add-flags "main:app" \
        --set-default ROMM_HOST 127.0.0.1 \
        --set-default ROMM_PORT 8080 \
        --run 'export GUNICORN_CMD_ARGS="--bind=''${ROMM_HOST}:''${ROMM_PORT} --worker-class uvicorn_worker.UvicornWorker --workers ''${WEB_SERVER_CONCURRENCY:-''${WEB_CONCURRENCY:-2}} --timeout ''${WEB_SERVER_TIMEOUT:-300} ''${GUNICORN_CMD_ARGS:-}"'

      # The RQ processes follow upstream's docker/init_scripts/init, whose
      # worker layout changes between releases; compare it when updating.
      # --with-scheduler releases delayed jobs, such as the watcher's rescans.
      rqWorker() {
        wrap ${final.passthru.pythonEnv}/bin/rq "$1" \
          --add-flags "worker --path $out/share/romm/backend --worker-class handler.rq_worker.$2" \
          --add-flags "--connection-class handler.redis_handler.RomMRedis --with-scheduler" \
          --add-flags '--results-ttl "''${TASK_RESULT_TTL:-86400}" --logging_level "''${LOGLEVEL:-INFO}"' \
          --add-flags "''${*:3}"
      }

      rqWorker romm-worker RomMWorker high default low
      # RomM refuses to queue a scan unless a worker listens on `scans`.
      rqWorker romm-scan-worker RomMWorker scans
      rqWorker romm-streaming-worker PreloadingWorker streaming

      # Runs the periodic tasks registered by tasks/cron_config.py.
      wrap ${final.passthru.pythonEnv}/bin/rq romm-scheduler \
        --add-flags "cron --path $out/share/romm/backend --connection-class handler.redis_handler.RomMRedis" \
        --add-flags '--logging-level "''${LOGLEVEL:-INFO}" tasks.cron_config'

      cat > $out/bin/romm-watcher <<EOF
      #!${pkgs.runtimeShell}
      export PYTHONPATH="$out/share/romm/backend"
      export PATH="${lib.makeBinPath [ pkgs.p7zip ]}:\$PATH"
      cd "$out/share/romm/backend"
      exec ${final.passthru.pythonEnv}/bin/watchfiles --target-type command \
        "${final.passthru.pythonEnv}/bin/python watcher.py" "\''${1:-\''${ROMM_BASE_PATH:-/var/lib/romm}/library}"
      EOF
      chmod +x $out/bin/romm-watcher

      runHook postInstall
    '';
  });
in {
  imports = [
    ./paperless.nix
    ./linkwarden.nix
    ./cloud.nix
    ./home-assistant.nix
    ./penpot.nix
  ];

  services.netbird.enable = true;

  services.immich = {
    enable = true;
    host = "0.0.0.0";
    openFirewall = true;
    mediaLocation = "/data/immich";
    secretsFile = "/run/secrets/immich";
    database.createDB = false;
  };
  sops.secrets.immich = {};
  database.immich = {};

  services.haproxy = {
    enable = true;
    settings.domain = "caladan.${domain}";
  };
  services.borgbackup.jobs.immich = import ../backup.nix domain "caladan" "immich" {
    paths = [
      "/data/immich/library"
      "/data/immich/upload"
      "/data/immich/profile"
    ];
  };

  ingress.books = {
    subdomain = "books";
    port = 10001;
  };
  services.stump = {
    enable = true;
    environmentFile = "/run/secrets/stump";
    environment = {
      STUMP_ALLOWED_ORIGINS = ''
        "tauri://localhost","https://tauri.localhost","https://books.caladan.cerberus-systems.de"
      '';
      STUMP_TRUST_PROXY_HEADERS = "true";
      SESSION_TTL = "2592000"; # 30 days
      STUMP_OIDC_ENABLED = "true";
      STUMP_OIDC_ISSUER_URL = "https://authentik.cerberus-systems.de/application/o/stump/";
      STUMP_OIDC_DISBALE_LOCAL_AUTH = "true";
    };
  };
  sops.secrets.stump = {};

  ingress.romm = {
    subdomain = "romm";
    port = 8080;
    proxyProtocol = true;
  };
  services.nginx.defaultListen = [ {
    addr = "127.0.0.1";
    port = 8080;
    proxyProtocol = true;
  }];
  database.romm = {};
  sops.secrets.romm = {};
  services.romm = {
    enable = true;
    port = 11100;
    package = romm';
    dataDir = "/data/romm";
    database.createLocally = false;
    nginx.virtualHost = "romm.caladan.${domain}";
    redis.port = 6380;
    environmentFile = "/run/secrets/romm";
    extraEnvironment = {
      OIDC_ENABLED = "true";
      OIDC_PROVIDER = "Authentik";
      OIDC_CLAIM_ROLES = "groups";
      OIDC_CLAIM_VIEWER = "partner";
      OIDC_USERNAME_ATTRIBUTE = "preferred_username";
      OIDC_ROLE_ADMIN = "jellyfin-admins";
      OIDC_SERVER_APPLICATION_URL = "https://authentik.${domain}/application/o/romm";
      OIDC_REDIRECT_URI = "https://romm.caladan.${domain}/api/oauth/openid";
      OIDC_AUTOLOGIN = "true";
      ROMM_BASE_URL = "https://romm.caladan.${domain}";
      DISABLE_SETUP_WIZARD = "true";
      HASHEOUS_API_ENABLED = "true";
    };
  };
  # Workaround until https://github.com/NixOS/nixpkgs/pull/594877 is merged
  systemd.services.romm-scan-worker = {
    description = "RomM RQ scan worker";
    wantedBy = [ "multi-user.target" ];
    after = [ "romm.service" ];
    requires = [ "romm.service" ];
    environment = config.systemd.services.romm-worker.environment;
    serviceConfig = config.systemd.services.romm-worker.serviceConfig // {
      ExecStart = "${config.services.romm.package}/bin/romm-scan-worker";
    };
  };
  systemd.services.romm-streaming-worker = {
    description = "RomM RQ streaming worker";
    wantedBy = [ "multi-user.target" ];
    after = [ "romm.service" ];
    requires = [ "romm.service" ];
    environment = config.systemd.services.romm-worker.environment;
    serviceConfig = config.systemd.services.romm-worker.serviceConfig // {
      ExecStart = "${config.services.romm.package}/bin/romm-streaming-worker";
    };
  };


  # Jellyfin
  networking.firewall.interfaces.br0.allowedUDPPorts = [ 1900 7359 ];
  ingress.jellyfin = {
    subdomain = "jellyfin";
    port = 8096;
  };
  services.jellyfin = {
    enable = true;
    logDir = "/var/log/jellyfin";
    dataDir = "/data/jellyfin";
  };
  systemd.services.jellyfin.serviceConfig.LogsDirectory = "jellyfin";
  users.users.jellyfin.extraGroups = [ "render" ];

  networking.firewall.allowedUDPPorts = [ 53 ];
  networking.firewall.allowedTCPPorts = [ 80 443 ];
  services.blocky = {
    enable = true;
    settings = {
      ports = {
        dns = "192.168.1.101:53";
        http = "127.0.0.1:4000";
      };
      upstreams.groups.default = [
        "https://dns.digitale-gesellschaft.ch/dns-query"
        "https://mozilla.cloudflare-dns.com/dns-query"
        "1.1.1.1"
        "8.8.8.8"
      ];
      customDNS.zone = ''
        $ORIGIN caladan.cerberus-systems.de.
        * 3600 CNAME @
        @ 3600 A 192.168.1.101
      '';
    };
  };

  services.audiobookshelf = {
    enable = true;
    host = "0.0.0.0";
    openFirewall = true;
    port = 8234;
  };

  services.samba = {
    enable = true;
    openFirewall = true;

    settings = {
      movies = {
        path = "/data/movies";
        browseable = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "directory mask" = "0755";
        "create mask" = "0644";
        "force user" = "jellyfin";
        "force group" = "jellyfin";
      };
      music = {
        path = "/data/music";
        browseable = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "directory mask" = "0755";
        "create mask" = "0644";
        "force user" = "jellyfin";
        "force group" = "jellyfin";
      };
      series = {
        path = "/data/series";
        browseable = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "directory mask" = "0755";
        "create mask" = "0644";
        "force user" = "jellyfin";
        "force group" = "jellyfin";
      };
      documentaries = {
        path = "/data/documentaries";
        browseable = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "directory mask" = "0755";
        "create mask" = "0644";
        "force user" = "jellyfin";
        "force group" = "jellyfin";
      };
      roms = {
        path = "/data/romm/library";
        browseable = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "directory mask" = "0755";
        "create mask" = "0644";
        "force user" = "romm";
        "force group" = "romm";
      };
      audiobooks = {
        path = "/data/audiobooks";
        browseable = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "directory mask" = "0755";
        "create mask" = "0644";
        "force user" = "audiobookshelf";
        "force group" = "audiobookshelf";
      };
      ebooks = {
        path = "/data/books";
        browseable = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "directory mask" = "0755";
        "create mask" = "0644";
        "force user" = "stump";
        "force group" = "stump";
      };

    };
  };
}
