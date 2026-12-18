{ lib, pkgs, domain, config, ... }:
{
  imports = [
    ./paperless.nix
    ./linkwarden.nix
    ./cloud.nix
    ./home-assistant.nix
    #./penpot.nix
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
    dataDir = "/data/romm";
    database.createLocally = false;
    nginx.virtualHost = "romm.caladan.${domain}";
    redis.port = 6380;
    environmentFile = "/run/secrets/romm";
    extraEnvironment = {
      OIDC_ENABLED = "true";
      OIDC_PROVIDER = "Authentik";
      OIDC_CLAIM_ROLES = "groups";
      OIDC_USERNAME_ATTRIBUTE = "preferred_username";
      OIDC_ROLE_ADMIN = "jellyfin-admins";
      OIDC_ROLE_VIEWER = "family";
      OIDC_SERVER_APPLICATION_URL = "https://authentik.${domain}/application/o/romm";
      OIDC_REDIRECT_URI = "https://romm.caladan.${domain}/api/oauth/openid";
      OIDC_AUTOLOGIN = "true";
      ROMM_BASE_URL = "https://romm.caladan.${domain}";
      DISABLE_SETUP_WIZARD = "true";
      HASHEOUS_API_ENABLED = "true";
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
  systemd.services.jellyfin = {
    environment.HOME = "/var/cache/jellyfin";
    serviceConfig.LogsDirectory = "jellyfin";
  };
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
