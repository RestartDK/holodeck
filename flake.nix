{
  description = "Holodeck FastAPI and webapp services";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/ff8c1669a92f2e940794464130164ea73ed8c9a6";
    bun2nix = {
      url = "github:nix-community/bun2nix/0f2a1f0b6f42cebe3b149bf62d38754c5e0e9729";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    uv2nix = {
      url = "github:pyproject-nix/uv2nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    pyproject-build-systems = {
      url = "github:pyproject-nix/build-system-pkgs";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.pyproject-nix.follows = "uv2nix/pyproject-nix";
      inputs.uv2nix.follows = "uv2nix";
    };
  };

  outputs =
    {
      nixpkgs,
      bun2nix,
      uv2nix,
      pyproject-build-systems,
      ...
    }:
    let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      b2n = bun2nix.packages.x86_64-linux.default;
      inherit (pkgs) lib;
      inherit (lib.fileset) fileFilter toSource unions;
      pythonFiles = fileFilter (file: file.hasExt "py");
      workspace = uv2nix.lib.workspace.loadWorkspace {
        workspaceRoot = toSource {
          root = ./.;
          fileset = unions [
            ./pyproject.toml
            ./uv.lock
            ./README.md
            (pythonFiles ./alveslib)
          ];
        };
      };
      pythonSet =
        (pkgs.callPackage uv2nix.inputs.pyproject-nix.build.packages {
          python = pkgs.python312;
        }).overrideScope
          (
            lib.composeManyExtensions [
              pyproject-build-systems.overlays.wheel
              (workspace.mkPyprojectOverlay { sourcePreference = "wheel"; })
            ]
          );
      pythonEnv = pythonSet.mkVirtualEnv "holodeck-python" workspace.deps.default;
      api = toSource {
        root = ./apps/backend/fastapi;
        fileset = lib.fileset.difference (pythonFiles ./apps/backend/fastapi) ./apps/backend/fastapi/tests;
      };

      web = ./apps/webapp;
    in
    {
      formatter.x86_64-linux = pkgs.nixfmt-tree;

      packages.x86_64-linux = {
        bun2nix = b2n;
        backend = pkgs.writeShellScriptBin "backend" ''
          : "''${APP_SECRET_KEY:?Set APP_SECRET_KEY for session signing}"
          cd ${api}
          exec ${pythonEnv}/bin/python -m uvicorn server:app --no-access-log \
            --host 127.0.0.1 --port "''${PORT:-''${BACKEND_PORT:-5000}}"
        '';

        webapp = pkgs.stdenvNoCC.mkDerivation {
          name = "holodeck-webapp";
          src = toSource {
            root = web;
            fileset = unions [
              (web + "/package.json")
              (web + "/bun.lock")
              (web + "/index.html")
              (web + "/vite.config.ts")
              (web + "/tsconfig.json")
              (web + "/tsconfig.app.json")
              (web + "/tsconfig.node.json")
              (web + "/server.mjs")
              (web + "/src")
              (web + "/public")
            ];
          };
          nativeBuildInputs = [
            b2n.hook
            pkgs.makeWrapper
          ];
          bunDeps = b2n.fetchBunDeps { bunNix = ./apps/webapp/bun.nix; };
          dontRunLifecycleScripts = true;
          bunInstallFlags = [
            "--offline"
            "--frozen-lockfile"
            "--backend=copyfile"
          ];
          # OAuth starts directly on the callback host. Other requests use /api.
          VITE_AUTH_BACKEND_URL = "https://api.holodeck.danielkumlin.com";
          buildPhase = ''
            runHook preBuild
            bun --bun run build
            runHook postBuild
          '';
          installPhase = ''
            runHook preInstall
            mkdir -p "$out/lib/webapp"
            cp -r dist server.mjs "$out/lib/webapp/"
            substituteInPlace "$out/lib/webapp/server.mjs" \
              --replace-fail "'0.0.0.0'" "'127.0.0.1'"
            # The renderer constructs these URLs dynamically, outside Vite's asset graph.
            textures=minecraft-threejs/src/static/textures/block
            install -Dm644 -t "$out/lib/webapp/dist/$textures" \
              ${./apps/minecraft-threejs/src/static/textures/block}/{grass_top_green,grass_block_side,dirt,stone,oak_log,oak_log_top,oak_planks,oak_leaves,sand,glass}.png
            install -Dm644 ${./apps/minecraft-threejs/LICENSE} "$out/share/licenses/minecraft-threejs/LICENSE"
            makeWrapper ${pkgs.bun}/bin/bun "$out/bin/webapp" \
              --add-flags "--no-env-file $out/lib/webapp/server.mjs" \
              --set-default PORT 3000 \
              --set-default BACKEND_PROXY_TARGET http://127.0.0.1:5000
            runHook postInstall
          '';
        };
      };
    };
}
