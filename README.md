<img src="assets/icon.svg" width="64" height="64" alt="">

# 9ahwa

Created in [T3 Code](https://t3.codes).

## Oracle Database 10g Express Edition on macOS, with Nix

Oracle XE 10g only exists as a 32-bit x86 Linux build, so this flake packages it
for Linux and runs it in a NixOS VM (QEMU; emulated x86 on Apple Silicon).

```sh
nix develop               # puts `oracle-xe` and `sqlplus` on your PATH
oracle-xe start           # boot the VM in the background (first boot creates the database)
sqlplus hr/hr             # the real SQL*Plus 10.2, in your terminal
oracle-xe stop            # shut down cleanly
```

Without `nix develop`: `nix run .#oracle-xe -- start`, `nix run .#sqlplus -- hr/hr`.
`nix run .` runs the VM in the foreground with its console in your terminal.

- Listener: `localhost:1521/XE`. Users: `hr/hr` (unlock it once, see below), `system/oracle`,
  `sys/oracle as sysdba`.
- APEX: <http://localhost:8080/apex>
- `sqlplus` runs in the VM over SSH, in the same directory you are in on the Mac (your
  home directory is shared into the VM at the same path). So `@script.sql`, `SPOOL`,
  `&` prompts, `/`, `SET SERVEROUTPUT ON` and exit codes all work, and `rlwrap` adds
  history and arrow keys. Use it from editors too, e.g. a Zed task running
  `sqlplus -s hr/hr @$ZED_FILE`.
- Unlock HR once: `sqlplus sys/oracle as sysdba`, then
  `alter user hr account unlock; alter user hr identified by hr;`
- Other commands: `oracle-xe status`, `oracle-xe log` (VM console), `oracle-xe ssh`.
- State (VM disk with the database, SSH key, console log): `~/.local/state/oracle-xe/`.
  Delete `oracle-xe.qcow2` to start over.

### On Linux (Fedora etc.)

The same VM and commands work on an x86_64 Linux machine, where QEMU uses KVM
(no emulation). Install Nix (e.g. `curl -fsSL https://install.determinate.systems/nix | sh -s -- install`),
make sure you can use KVM (`ls -l /dev/kvm`; if needed `sudo usermod -aG kvm $USER` and
log in again), then use the commands above (`nix develop`, `oracle-xe start`, `sqlplus hr/hr`).
Nothing is installed system-wide and SELinux is not involved: the database lives in the VM.

On macOS, building needs an `x86_64-linux` builder (for example Determinate Nix's native
Linux builder). Nothing 32-bit is built: the i686 glibc and libaio come from
cache.nixos.org.

Flake outputs:

- `packages.x86_64-linux.oracle-xe`: the patched Oracle home
- `nixosModules.oracle-xe`: `services.oracle-xe.{enable,package,password,openFirewall}`
- `packages.<darwin>.vm`: the VM (`nix run .` starts it)

Downloading Oracle XE means accepting the Oracle Technology Network license.
