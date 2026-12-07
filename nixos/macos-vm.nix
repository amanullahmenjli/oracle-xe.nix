# The NixOS VM that runs Oracle XE on a Mac (QEMU, x86_64 guest).
#
# Besides the database it provides what the Mac-side `sqlplus` and `oracle-xe`
# commands (pkgs/macos-tools.nix) need:
#  * sshd on 127.0.0.1:10022, root login only with the key the Mac side
#    generates in ~/.local/state/oracle-xe,
#  * the Mac home directory mounted at /mnt/host-home (and linked at its Mac
#    path), so @file, SPOOL and relative paths work as on the Mac,
#  * `xe-remote`, which runs the real SQL*Plus in the caller's directory.
{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:

let
  pkg = config.services.oracle-xe.package;

  # Client-side Oracle Net config: same aliases as the server's, but logs go to
  # /tmp instead of the current (Mac) directory.
  tnsAdmin = pkgs.runCommand "oracle-xe-tns-admin" { } ''
    mkdir -p $out
    cp ${pkg}/network/admin/tnsnames.ora $out/
    cat > $out/sqlnet.ora <<'EOF'
    LOG_DIRECTORY_CLIENT = /tmp
    TRACE_DIRECTORY_CLIENT = /tmp
    EOF
  '';

  # xe-remote HOST_HOME HOST_PWD [sqlplus args...]
  xe-remote = pkgs.writeShellScriptBin "xe-remote" ''
    set -u
    host_home=$1 host_pwd=$2
    shift 2

    # Make the Mac path of the home directory valid inside the VM too.
    case "$host_home" in
      /mnt/* | / | "") ;;
      *)
        if [ ! -e "$host_home" ] || [ -L "$host_home" ]; then
          mkdir -p "$(dirname "$host_home")"
          ln -sfn /mnt/host-home "$host_home"
        fi
        ;;
    esac
    if ! cd "$host_pwd" 2>/dev/null; then
      echo "note: $host_pwd is not under $host_home, running in $host_home" >&2
      cd /mnt/host-home
    fi

    export ORACLE_HOME=${pkg} ORACLE_SID=XE TWO_TASK=XE TNS_ADMIN=${tnsAdmin}
    export NLS_LANG=AMERICAN_AMERICA.AL32UTF8
    # rlwrap (history, arrow keys) needs a terminal with a known width.
    cols=$(${pkgs.coreutils}/bin/stty size 2>/dev/null | ${pkgs.coreutils}/bin/cut -d" " -f2)
    if [ -t 0 ] && [ -t 1 ] && [ "''${cols:-0}" -gt 0 ]; then
      exec ${lib.getExe pkgs.rlwrap} -i -c -H /root/.sqlplus_history ${pkg}/bin/sqlplus "$@"
    else
      exec ${pkg}/bin/sqlplus "$@"
    fi
  '';

  # sshd: only the public key the Mac generated (shared read-only).
  authorizedKeys = pkgs.writeShellScript "xe-authorized-keys" ''
    [ "$1" = root ] && exec ${pkgs.coreutils}/bin/cat /mnt/oracle-xe-state/id_ed25519.pub
    exit 0
  '';
in
{
  imports = [ "${modulesPath}/virtualisation/qemu-vm.nix" ];

  services.oracle-xe.enable = true;

  # The initrd copies a few ncurses terminfo entries. On a case-insensitive
  # macOS disk Nix stores colliding names like terminfo/l (vs terminfo/L) as
  # "l~nix~case~hack~1", and the Determinate Linux builder reads that store
  # as-is. Copy the entries from whichever name exists.
  boot.initrd.systemd.contents =
    let
      entries = [
        "l/linux"
        "v/vt100"
        "v/vt102"
        "v/vt220"
      ];
      terminfo = pkgs.runCommand "initrd-terminfo" { } ''
        for e in ${toString entries}; do
          d=''${e%/*}; n=''${e#*/}
          for src in ${pkgs.ncurses}/share/terminfo/{$d,$d~nix~case~hack~*}/$n; do
            if [ -e "$src" ]; then
              install -D -m 444 "$src" "$out/$e"
              break
            fi
          done
          [ -e "$out/$e" ]
        done
      '';
    in
    lib.listToAttrs (
      map (e: lib.nameValuePair "/etc/terminfo/${e}" { source = lib.mkForce "${terminfo}/${e}"; }) entries
    );

  # Show database creation / startup progress on the VM console.
  systemd.services.oracle-xe.serviceConfig.StandardOutput = "journal+console";

  # Under emulation the disk can take longer than systemd's default 90s to
  # show up; one boot fell into emergency mode that way.
  boot.kernelParams = [
    "rd.systemd.default_device_timeout_sec=300"
    "systemd.default_device_timeout_sec=300"
  ];

  networking.hostName = "oracle-xe";
  services.getty.autologinUser = "root";
  users.users.root.initialPassword = "";

  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "prohibit-password";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
    # sshd insists the command is root-owned; /etc copies are, store paths
    # seen through the 9p mount may not be.
    authorizedKeysCommand = "/etc/ssh/xe-authorized-keys %u";
    authorizedKeysCommandUser = "nobody";
  };
  environment.etc."ssh/xe-authorized-keys" = {
    source = authorizedKeys;
    mode = "0755";
  };

  environment.systemPackages = [ xe-remote ];

  virtualisation = {
    graphics = false;
    memorySize = 2048;
    cores = 2;
    diskSize = 8192;
    # Overridable with NIX_DISK_IMAGE.
    diskImage = "$HOME/.local/state/oracle-xe/oracle-xe.qcow2";

    sharedDirectories = {
      host-home = {
        source = ''"$HOME"'';
        target = "/mnt/host-home";
        writable = true;
      };
      oracle-xe-state = {
        source = ''"$HOME/.local/state/oracle-xe/share"'';
        target = "/mnt/oracle-xe-state";
      };
    };

    forwardPorts =
      map
        (p: {
          from = "host";
          host.address = "127.0.0.1";
          host.port = p.host;
          guest.port = p.guest;
        })
        [
          {
            host = 1521;
            guest = 1521;
          }
          {
            host = 8080;
            guest = 8080;
          }
          {
            host = 10022;
            guest = 22;
          }
        ];
  };

  # Interactive shells only: anything printed for `ssh vm cmd` would end up in
  # the output of the Mac-side `sqlplus`.
  environment.interactiveShellInit = ''
    echo "Oracle XE: 'systemctl status oracle-xe', 'journalctl -fu oracle-xe', 'xe-sqlplus'. Power off with 'poweroff'."
  '';

  system.stateVersion = "26.05";
}
