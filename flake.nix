{
  description = "A lightweight IPython notebook environment for Neovim";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
    }:
    {
      overlays.default = final: _prev: {
        nippy-nvim =
          self.packages.${final.stdenv.hostPlatform.system}.nippy-nvim;
      };
    }
    // flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        lovelyNumpy = pkgs.python3Packages.buildPythonPackage {
          pname = "lovely-numpy";
          version = "0.2.23";
          pyproject = true;
          src = pkgs.fetchFromGitHub {
            owner = "xl0";
            repo = "lovely-numpy";
            rev = "refs/tags/0.2.23";
            sha256 = "1msmd9j4p11n0i3k19xd3jzsc4a86lfz30is1yb75apz34dhajw2";
          };
          build-system = [ pkgs.python3Packages.setuptools ];
          dependencies = with pkgs.python3Packages; [
            fastcore
            matplotlib
            numpy
          ];
          pythonImportsCheck = [ "lovely_numpy" ];
        };
        lovelyTensors = pkgs.python3Packages.buildPythonPackage {
          pname = "lovely-tensors";
          version = "0.1.22";
          pyproject = true;
          src = pkgs.fetchFromGitHub {
            owner = "xl0";
            repo = "lovely-tensors";
            rev = "refs/tags/0.1.22";
            sha256 = "1y50vr9cklqmv6ig2qh8h49796626xah35a6qs0pm01nrfhld7jl";
          };
          build-system = [ pkgs.python3Packages.setuptools ];
          dependencies = with pkgs.python3Packages; [
            lovelyNumpy
            torch
          ];
          pythonImportsCheck = [ "lovely_tensors" ];
        };
        python = pkgs.python3.withPackages (
          pythonPackages: with pythonPackages; [
            ipython
            lovelyNumpy
            lovelyTensors
            pandas
            polars
            pytest
            pytest-asyncio
            sympy
            torch
            torchinfo
            xarray
          ]
        );
        runtimeSource = pkgs.lib.fileset.toSource {
          root = ./.;
          fileset = pkgs.lib.fileset.unions [
            (pkgs.lib.fileset.fileFilter (file: file.hasExt "txt") ./doc)
            (pkgs.lib.fileset.fileFilter (file: file.hasExt "lua") ./lua)
            (pkgs.lib.fileset.fileFilter (file: file.hasExt "py") ./python)
          ];
        };
        plugin = pkgs.vimUtils.buildVimPlugin {
          pname = "nippy-nvim";
          version = "0.1.0-dev";
          src = runtimeSource;
        };
        consumer = pkgs.wrapNeovimUnstable pkgs.neovim-unwrapped {
          plugins = [ plugin ];
        };
        overlayPackage =
          (import nixpkgs {
            inherit system;
            overlays = [ self.overlays.default ];
          }).nippy-nvim;

        test = pkgs.writeShellApplication {
          name = "nippy-test";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.neovim
            python
          ];
          text = ''
            cd ${self}

            test_root="$(mktemp -d)"
            trap 'rm -rf "$test_root"' EXIT

            export HOME="$test_root"
            export XDG_CACHE_HOME="$test_root/cache"
            export XDG_DATA_HOME="$test_root/data"
            export XDG_STATE_HOME="$test_root/state"
            export NVIM_LOG_FILE="$test_root/nvim.log"
            export PYTHONPATH=${self}/python
            mkdir -p \
              "$XDG_CACHE_HOME" \
              "$XDG_DATA_HOME" \
              "$XDG_STATE_HOME"

            nvim --headless \
              -u tests/minimal_init.lua \
              -i NONE \
              -c "lua dofile('tests/run_unit.lua')"

            python -m pytest -q \
              -o "cache_dir=$XDG_CACHE_HOME/pytest" \
              tests/python
          '';
        };
      in
      {
        packages.default = plugin;
        packages.nippy-nvim = plugin;

        apps.default = self.apps.${system}.test;

        apps.test = {
          type = "app";
          program = "${test}/bin/nippy-test";
          meta.description = "Run the Nippy Lua and Python test suites";
        };

        checks.package = plugin;

        checks.tests =
          pkgs.runCommand "nippy-tests"
            {
              nativeBuildInputs = [ test ];
            }
            ''
              cd ${self}
              nippy-test
              touch "$out"
            '';

        checks.consumption =
          pkgs.runCommand "nippy-consumption"
            {
              nativeBuildInputs = [ consumer ];
            }
            ''
              export HOME="$TMPDIR/home"
              export XDG_DATA_HOME="$TMPDIR/data"
              export XDG_STATE_HOME="$TMPDIR/state"
              mkdir -p "$HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME"

              test "${overlayPackage}" = "${plugin}"
              test -s "${plugin}/doc/tags"
              nvim --headless -i NONE \
                -c 'lua assert(type(require("nippy").setup) == "function")' \
                -c 'help nippy.nvim' \
                -c 'lua assert(vim.bo.filetype == "help")' \
                -c quitall
              touch "$out"
            '';

        checks.lint =
          pkgs.runCommand "nippy-lint"
            {
              nativeBuildInputs = [
                pkgs.basedpyright
                pkgs.luajitPackages.luacheck
                pkgs.ruff
                pkgs.stylua
                python
              ];
            }
            ''
              cd ${self}
              export PYTHONPATH=${self}/python
              export RUFF_CACHE_DIR="$TMPDIR/ruff-cache"

              luacheck lua tests
              stylua --check lua tests
              ruff check python tests/python
              ruff format --check python tests/python
              basedpyright python tests/python
              touch "$out"
            '';

        devShells.default = pkgs.mkShell {
          packages = [
            pkgs.basedpyright
            pkgs.lua-language-server
            pkgs.luajitPackages.luacheck
            pkgs.nixfmt
            pkgs.ruff
            pkgs.stylua
            python
            test
          ];
        };

        formatter = pkgs.nixfmt;
      }
    );
}
