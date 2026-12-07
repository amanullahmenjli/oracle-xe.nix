{
  description = "Oracle Database 10g Express Edition (XE) as a Nix package, NixOS module, and a NixOS VM you can run on macOS";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      lib = nixpkgs.lib;
      darwinSystems = [
        "aarch64-darwin"
        "x86_64-darwin"
      ];
      # Hosts that get the VM and the `oracle-xe` / `sqlplus` commands. On
      # x86_64-linux (e.g. Fedora) QEMU uses KVM, so nothing is emulated.
      vmHosts = darwinSystems ++ [ "x86_64-linux" ];

      allowOracle = {
        allowUnfreePredicate = pkg: lib.getName pkg == "oracle-xe";
      };

      pkgsLinux = import nixpkgs {
        system = "x86_64-linux";
        config = allowOracle;
      };

      # The guest is always x86_64-linux: XE 10g only exists for x86. On Apple
      # Silicon QEMU emulates it; the VM's store paths are built by a Linux
      # builder (e.g. Determinate Nix's native Linux builder).
      mkVM =
        hostSystem:
        lib.nixosSystem {
          modules = [
            self.nixosModules.oracle-xe
            ./nixos/macos-vm.nix
            {
              nixpkgs.hostPlatform = "x86_64-linux";
              nixpkgs.config = allowOracle;
              services.oracle-xe.package = self.packages.x86_64-linux.oracle-xe;
              virtualisation.host.pkgs = nixpkgs.legacyPackages.${hostSystem};
            }
          ];
        };

      toolsFor =
        system:
        nixpkgs.legacyPackages.${system}.callPackage ./pkgs/macos-tools.nix {
          vm = self.packages.${system}.vm;
        };
    in
    {
      nixosModules.oracle-xe = ./nixos/oracle-xe.nix;
      nixosModules.default = self.nixosModules.oracle-xe;

      overlays.default = final: prev: {
        oracle-xe = final.callPackage ./pkgs/oracle-xe.nix { };
      };

      packages = lib.recursiveUpdate (lib.genAttrs vmHosts (system: {
        vm = self.nixosConfigurations."oracle-xe-${system}".config.system.build.vm;
        tools = toolsFor system;
        default = self.packages.${system}.tools;
      })) {
        x86_64-linux.oracle-xe = pkgsLinux.callPackage ./pkgs/oracle-xe.nix { };
      };

      nixosConfigurations = lib.listToAttrs (
        map (system: lib.nameValuePair "oracle-xe-${system}" (mkVM system)) vmHosts
      );

      apps = lib.genAttrs vmHosts (
        system:
        let
          tools = self.packages.${system}.tools;
        in
        {
          # `nix run .` = `oracle-xe console` (VM in the foreground).
          default = {
            type = "app";
            program = toString (
              nixpkgs.legacyPackages.${system}.writeShellScript "oracle-xe-console" ''
                exec ${tools}/bin/oracle-xe console "$@"
              ''
            );
          };
          oracle-xe = {
            type = "app";
            program = "${tools}/bin/oracle-xe";
          };
          sqlplus = {
            type = "app";
            program = "${tools}/bin/sqlplus";
          };
        }
      );

      devShells = lib.genAttrs vmHosts (system: {
        default = nixpkgs.legacyPackages.${system}.mkShell {
          packages = [ self.packages.${system}.tools ];
        };
      });
    };
}
