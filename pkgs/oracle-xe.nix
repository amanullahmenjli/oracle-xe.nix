# Oracle Database 10g Express Edition (10.2.0.1), repackaged for Nix.
#
# Oracle only ships XE 10g as a prebuilt 32-bit x86 Linux build. This
# derivation unpacks Oracle's .deb into the store as a read-only ORACLE_HOME:
#
#  * every ELF file is patched to use the 32-bit glibc / libaio from nixpkgs,
#  * hardcoded /usr/lib/oracle/xe paths point at $out (ORACLE_HOME) or at
#    `stateDir` (data files, logs, admin dirs),
#  * directories Oracle writes into at runtime are symlinks into `stateDir`,
#  * the config templates Oracle's `configure` step would fill in are filled
#    in at build time.
#
# Nothing 32-bit is executed while building, so it builds on an x86_64-linux
# builder (including one backed by Rosetta) as long as the i686 libraries come
# from the binary cache.
{
  lib,
  stdenvNoCC,
  fetchurl,
  dpkg,
  patchelf,
  pkgsi686Linux,
  stateDir ? "/var/lib/oracle-xe",
  listenerPort ? 1521,
  httpPort ? 8080,
  sgaTarget ? 512 * 1024 * 1024,
  pgaTarget ? 128 * 1024 * 1024,
}:

let
  oracleHome = "/usr/lib/oracle/xe/app/oracle/product/10.2.0/server";

  libs32 = [
    pkgsi686Linux.glibc # libc, libm, libdl, libpthread, librt, libnsl.so.1
    pkgsi686Linux.libaio
    pkgsi686Linux.gcc.cc.lib # libgcc_s (ons)
  ];

  # Directories Oracle writes into below ORACLE_HOME.
  writableDirs = [
    "dbs"
    "config/log"
    "rdbms/audit"
    "rdbms/log"
    "network/log"
    "network/trace"
  ];
in
stdenvNoCC.mkDerivation {
  pname = "oracle-xe";
  version = "10.2.0.1";

  # Oracle still hosts this in its legacy Debian repository. Downloading it
  # means accepting the Oracle Technology Network license for XE.
  src = fetchurl {
    url = "https://oss.oracle.com/debian/dists/unstable/non-free/binary-i386/oracle-xe-universal_10.2.0.1-1.1_i386.deb";
    # Oracle's Packages index lists MD5 3140db681260242c6e5951edfd5c17b5.
    hash = "sha256-HBjTlEFFYhuVzYGakuhmHGA6jpAaT6hR+aMHGpMXOUQ=";
  };

  nativeBuildInputs = [
    dpkg
    patchelf
  ];

  unpackPhase = ''
    runHook preUnpack
    dpkg-deb --fsys-tarfile "$src" | tar -x --no-same-owner --no-same-permissions .${oracleHome}
    runHook postUnpack
  '';

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    mkdir -p $out
    cp -a .${oracleHome}/. $out/
    chmod -R u+w $out
    cd $out

    # Not needed: the seed database stays (it is the clone source), but the
    # leftover patch directory and the sample init.ora go.
    rm -rf rdbms/admin/patch dbs/init.ora

    # Hardcoded install paths -> store path / state directory (text files only).
    grep -rIlZ /usr/lib/oracle/xe . | xargs -0 sed -i \
      -e 's|${oracleHome}|'"$out"'|g' \
      -e 's|/usr/lib/oracle/xe|${stateDir}|g'

    # What `/etc/init.d/oracle-xe configure` and the postinst would fill in.
    sed -i \
      -e 's|%sga_target%|${toString sgaTarget}|g' \
      -e 's|%pga_aggregate_target%|${toString pgaTarget}|g' \
      config/scripts/init.ora config/scripts/initXETemp.ora
    cat >> config/scripts/init.ora <<'EOF'
    local_listener="(ADDRESS = (PROTOCOL=TCP) (HOST=localhost) (PORT=${toString listenerPort}))"
    EOF
    sed -i -e 's|%hostname%|0.0.0.0|g' -e 's|%port%|${toString listenerPort}|g' network/admin/listener.ora
    sed -i -e 's|%hostname%|localhost|g' -e 's|%port%|${toString listenerPort}|g' network/admin/tnsnames.ora
    sed -i -e 's|%httpport%|${toString httpPort}|g' config/scripts/postDBCreation.sql

    for d in ${lib.escapeShellArgs writableDirs}; do
      rm -rf "$d"
      ln -s "${stateDir}/home/$d" "$d"
    done

    # Point every 32-bit x86 executable / shared library at the Nix-provided
    # loader and libraries. (Object files and a stray big-endian
    # lib/hsdb_ora.so from another platform are left alone.)
    interp=${pkgsi686Linux.glibc}/lib/ld-linux.so.2
    rpath='$ORIGIN:$ORIGIN/../lib'":$out/lib:$out/rdbms/lib:$out/ctx/lib:${lib.makeLibraryPath libs32}"
    find . -type f -size +52c -print0 | while IFS= read -r -d "" f; do
      # ELF magic, 32-bit, little-endian; e_type EXEC/DYN; e_machine i386.
      hdr=$(od -An -tx1 -N20 "$f" | tr -d ' \n')
      case "$hdr" in
        7f454c460101*) ;;
        *) continue ;;
      esac
      case "''${hdr:32:8}" in
        02000300 | 03000300) ;;
        *) continue ;;
      esac
      if patchelf --print-interpreter "$f" >/dev/null 2>&1; then
        patchelf --set-interpreter "$interp" "$f"
      fi
      patchelf --set-rpath "$rpath" "$f"
    done

    runHook postInstall
  '';

  # Leave Oracle's binaries alone apart from the patching above.
  dontStrip = true;
  dontPatchELF = true;

  passthru = {
    inherit oracleHome stateDir writableDirs;
    oracleSid = "XE";
  };

  meta = {
    description = "Oracle Database 10g Express Edition";
    homepage = "https://www.oracle.com/database/technologies/xe-prior-release-downloads.html";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
  };
}
