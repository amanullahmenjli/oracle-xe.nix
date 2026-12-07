# Mac-side commands for the Oracle XE VM:
#
#   oracle-xe start|stop|status|log|ssh|console   run the VM in the background
#   sqlplus [args]                                the VM's SQL*Plus, in your terminal
#
# `sqlplus` runs the real SQL*Plus 10.2 inside the VM over SSH, in the same
# directory you are in on the Mac (your home directory is shared into the VM),
# so `@script.sql`, `SPOOL`, `&` prompts, `/` and SET commands all behave as
# in SQL*Plus. Connections go through the listener: use `hr/hr`,
# `system/oracle`, or `sys/oracle as sysdba`.
{
  lib,
  writeShellApplication,
  symlinkJoin,
  openssh,
  coreutils,
  gnugrep,
  vm,
}:

let
  common = ''
    STATE="$HOME/.local/state/oracle-xe"
    KEY="$STATE/id_ed25519"
    SSH_PORT=10022
    LOG="$STATE/console.log"
    PIDFILE="$STATE/vm.pid"
    export LOG

    # -F /dev/null: ignore the system and user ssh_config. Fedora's
    # crypto-policies config uses options (GSSAPIKexAlgorithms) that this
    # openssh does not know, which makes every connection fail.
    SSH_OPTS=(-F /dev/null -p "$SSH_PORT" -i "$KEY"
      -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)

    vm_ssh() {
      ssh -q "''${SSH_OPTS[@]}" -o ConnectTimeout=5 -o BatchMode=yes \
        root@127.0.0.1 "$@"
    }

    # PID of the VM's QEMU (the launch script execs it), if it is running.
    vm_pid() {
      local pid
      pid=$(cat "$PIDFILE" 2>/dev/null) || return 0
      if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null \
        && ps -p "$pid" -o command= | grep -qE 'run-oracle-xe-vm|qemu-system'; then
        echo "$pid"
      fi
    }
  '';

  oracle-xe = writeShellApplication {
    name = "oracle-xe";
    runtimeInputs = [
      openssh
      coreutils
      gnugrep
    ];
    text = ''
      ${common}

      prepare() {
        mkdir -p "$STATE/share"
        if [ ! -f "$KEY" ]; then
          ssh-keygen -q -t ed25519 -N "" -C oracle-xe-vm -f "$KEY"
        fi
        cp "$KEY.pub" "$STATE/share/id_ed25519.pub"
      }

      wait_ready() {
        local i=0 state
        while :; do
          if [ -z "$(vm_pid)" ]; then
            echo "The VM stopped. Last console lines:" >&2
            tail -n 30 "$LOG" >&2
            exit 1
          fi
          state=$(vm_ssh systemctl is-active oracle-xe 2>/dev/null || true)
          case "$state" in
            active) return 0 ;;
            failed)
              echo "The oracle-xe service failed:" >&2
              vm_ssh journalctl -u oracle-xe -n 40 --no-pager >&2 || true
              exit 1
              ;;
          esac
          i=$((i + 1))
          if [ $((i % 10)) -eq 0 ]; then echo "  still starting ($((i * 3))s)..." >&2; fi
          sleep 3
        done
      }

      case "''${1:-help}" in
        start)
          if [ -n "$(vm_pid)" ]; then
            echo "The VM is already running."
          else
            prepare
            echo "Starting the Oracle XE VM in the background (console: $LOG)..."
            nohup ${vm}/bin/run-oracle-xe-vm </dev/null >"$LOG" 2>&1 &
            echo $! >"$PIDFILE"
          fi
          wait_ready
          echo "Oracle XE is ready: localhost:1521/XE, APEX http://localhost:8080/apex, 'sqlplus hr/hr'."
          ;;
        stop)
          pid=$(vm_pid)
          if [ -z "$pid" ]; then echo "The VM is not running."; exit 0; fi
          echo "Shutting down (Oracle closes the database first)..."
          vm_ssh poweroff || true
          for _ in $(seq 1 100); do
            kill -0 "$pid" 2>/dev/null || { echo "Stopped."; exit 0; }
            sleep 2
          done
          echo "The VM did not power off; stopping QEMU." >&2
          kill -TERM "$pid"
          ;;
        status)
          if [ -z "$(vm_pid)" ]; then echo "VM: stopped"; exit 0; fi
          echo "VM: running"
          svc=$(vm_ssh systemctl is-active oracle-xe 2>/dev/null) || true
          echo "oracle-xe service: ''${svc:-unreachable}"
          ;;
        log) exec tail -n 50 -f "$LOG" ;;
        ssh) shift; exec ssh -t "''${SSH_OPTS[@]}" root@127.0.0.1 "$@" ;;
        console)
          if [ -n "$(vm_pid)" ]; then echo "The VM is already running in the background; use 'oracle-xe ssh'." >&2; exit 1; fi
          prepare
          echo "Quit with Ctrl-a x, or run 'poweroff' in the VM."
          echo $$ >"$PIDFILE"
          exec ${vm}/bin/run-oracle-xe-vm
          ;;
        *)
          cat <<EOF
      Usage: oracle-xe <command>
        start     boot the VM in the background and wait for the database
        stop      shut the database and the VM down cleanly
        status    show whether the VM and the database are up
        log       follow the VM console
        ssh       root shell in the VM
        console   run the VM in the foreground, console in this terminal
      Then use 'sqlplus hr/hr' (or system/oracle, sys/oracle as sysdba).
      EOF
          ;;
      esac
    '';
  };

  sqlplus = writeShellApplication {
    name = "sqlplus";
    runtimeInputs = [
      openssh
      coreutils
      gnugrep
    ];
    text = ''
      ${common}

      if [ -z "$(vm_pid)" ] || [ ! -f "$KEY" ]; then
        echo "The Oracle XE VM is not running. Start it with: oracle-xe start" >&2
        exit 1
      fi

      # Interactive terminal -> allocate one in the VM (prompts, rlwrap, Ctrl-C).
      tty=-T
      if [ -t 0 ] && [ -t 1 ]; then tty=-t; fi

      # shellcheck disable=SC2029 # the arguments are quoted for the remote shell on purpose
      exec ssh "$tty" -q "''${SSH_OPTS[@]}" -o ConnectTimeout=5 -o BatchMode=yes \
        root@127.0.0.1 "xe-remote $(printf '%q ' "$HOME" "$PWD" "$@")"
    '';
  };
in
symlinkJoin {
  name = "oracle-xe-macos-tools";
  paths = [
    oracle-xe
    sqlplus
  ];
  passthru = { inherit oracle-xe sqlplus; };
  meta.description = "Mac commands to run the Oracle XE VM and its SQL*Plus";
}
