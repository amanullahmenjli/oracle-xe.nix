# NixOS module: services.oracle-xe
#
# Runs Oracle Database 10g Express Edition from the read-only store package.
# On first start it clones the seed database Oracle ships (the same steps as
# `/etc/init.d/oracle-xe configure`); later starts just start the instance.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.oracle-xe;
  pkg = cfg.package;
  inherit (pkg.passthru) stateDir writableDirs oracleSid;

  oracleEnv = {
    ORACLE_HOME = "${pkg}";
    ORACLE_SID = oracleSid;
    NLS_LANG = "AMERICAN_AMERICA.AL32UTF8";
  };

  # Local SQL*Plus as the oracle user, e.g. `xe-sqlplus` (/ as sysdba) or
  # `xe-sqlplus system/oracle`.
  xe-sqlplus = pkgs.writeShellScriptBin "xe-sqlplus" ''
    if [ $# -eq 0 ]; then set -- / as sysdba; fi
    exec ${pkgs.util-linux}/bin/runuser -u oracle -- ${lib.getExe' pkgs.coreutils "env"} \
      ${lib.concatStringsSep " " (lib.mapAttrsToList (n: v: "${n}=${v}") oracleEnv)} \
      ${pkg}/bin/sqlplus "$@"
  '';
in
{
  options.services.oracle-xe = {
    enable = lib.mkEnableOption "Oracle Database 10g Express Edition";

    package = lib.mkOption {
      type = lib.types.package;
      description = "The oracle-xe package. Ports, memory and state directory are package arguments.";
    };

    password = lib.mkOption {
      type = lib.types.str;
      default = "oracle";
      description = ''
        Password set for SYS and SYSTEM when the database is first created.
        It ends up in the Nix store, so only use this for development.
        Must not contain quotes.
      '';
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Open the listener (1521) and APEX/XDB HTTP (8080) ports.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !(lib.hasInfix "'" cfg.password || lib.hasInfix "\"" cfg.password);
        message = "services.oracle-xe.password must not contain quotes";
      }
    ];

    users.groups.dba = { };
    users.users.oracle = {
      isSystemUser = true;
      group = "dba";
      home = stateDir;
      shell = pkgs.bash;
    };

    # Values Oracle's preinst would set.
    boot.kernel.sysctl = {
      "kernel.sem" = "250 32000 100 128";
      "kernel.shmmax" = 536870912;
      "kernel.shmmni" = 4096;
      "kernel.shmall" = 2097152;
      "fs.file-max" = 65536;
      "net.ipv4.ip_local_port_range" = "1024 65000";
    };

    # Every level is listed: tmpfiles would otherwise create missing parents
    # as root and then refuse the oracle-owned directories below them.
    systemd.tmpfiles.rules =
      let
        ancestors =
          path:
          let
            parts = lib.splitString "/" path;
          in
          map (n: lib.concatStringsSep "/" (lib.take n parts)) (lib.range 1 (lib.length parts));
        dirs = lib.unique (
          lib.concatMap ancestors (
            [
              "oradata/XE"
              "app/oracle/flash_recovery_area"
            ]
            ++ map (d: "home/${d}") writableDirs
          )
        );
      in
      map (d: "d ${stateDir}/${d} 0750 oracle dba - -") ([ "" ] ++ dirs);

    environment.systemPackages = [ xe-sqlplus ];
    environment.variables = oracleEnv;

    networking.firewall.allowedTCPPorts = lib.mkIf cfg.openFirewall [
      1521
      8080
    ];

    systemd.services.oracle-xe = {
      description = "Oracle Database 10g Express Edition";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      environment = oracleEnv // {
        LC_ALL = "C";
      };
      # sqlplus `host` commands (orapwd during creation) go through /bin/sh.
      path = with pkgs; [
        bash
        coreutils
        gnugrep
        procps
      ];

      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = "oracle";
        Group = "dba";
        WorkingDirectory = stateDir;
        # Creating the database under emulation takes a while.
        TimeoutStartSec = "infinity";
        TimeoutStopSec = "5min";
        LimitNOFILE = 65536;
        LimitNPROC = 16384;
        ExecStop = pkgs.writeShellScript "oracle-xe-stop" ''
          ${pkg}/bin/sqlplus -s /nolog @${pkg}/config/scripts/stopdb.sql
          ${pkg}/bin/lsnrctl stop
        '';
      };

      script = ''
        set -euo pipefail
        running() { pgrep -f '^xe_pmon_XE' >/dev/null; }

        ${pkg}/bin/lsnrctl start

        # First start: clone the seed database. The control file marks a
        # finished clone, so a failure in the steps after it does not clone
        # again over the existing database on the next start.
        if [ ! -e ${stateDir}/oradata/XE/control.dbf ]; then
          echo "Creating the XE database from the seed (first start)..."
          sh ${pkg}/config/scripts/XE.sh
          if grep -qs ORA-44410 ${stateDir}/home/config/log/*.log || ! running; then
            echo "Database creation failed, see ${stateDir}/home/config/log" >&2
            tail -n 40 ${stateDir}/home/config/log/*.log >&2 || true
            exit 1
          fi
        elif ! running; then
          ${pkg}/bin/sqlplus -s /nolog @${pkg}/config/scripts/startdb.sql
        fi

        if [ ! -e ${stateDir}/.configured ]; then
          ${pkg}/bin/sqlplus -s / as sysdba <<'SQL'
        whenever sqlerror exit failure
        alter user sys identified by "${cfg.password}";
        alter user system identified by "${cfg.password}";
        exit
        SQL
          # Let XDB's HTTP port (APEX) answer non-local clients, which includes
          # connections forwarded into a VM. Right after startup the instance
          # may not have registered with the listener yet, and this fails with
          # ORA-31112, so register first and retry.
          xdb_ok=
          for _ in $(seq 1 12); do
            if ${pkg}/bin/sqlplus -s / as sysdba <<'SQL'
        whenever sqlerror exit failure
        alter system register;
        exec dbms_xdb.setlistenerlocalaccess(false);
        exit
        SQL
            then
              xdb_ok=1
              break
            fi
            sleep 5
          done
          if [ -z "$xdb_ok" ]; then
            echo "warning: could not open the XDB HTTP port (APEX) to remote clients; it stays local-only" >&2
          fi
          touch ${stateDir}/.configured
        fi

        running || { echo "Oracle XE did not start" >&2; exit 1; }
        echo "Oracle XE is ready"
      '';
    };
  };
}
