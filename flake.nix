{
  description = "avalon-bonsai — OxCaml Bonsai web client (hermetic build from the dune lock)";

  # OxCaml (ocaml-variants.5.4.0+ox) and the Jane Street Bonsai preview packages are not in
  # nixpkgs — they live only in github.com/oxcaml/opam-repository. `dune pkg lock` resolves
  # them (dune-workspace.pkg, dune-pkg.lock/), and nix/dune-lock turns every locked package
  # into a derivation of its own, the compiler included (docs/dune-lock-nix.md). The
  # compiler is built from source; expect a slow first build unless a binary cache is
  # configured (`nixConfig` below adds the one CI pushes to).
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";

    # The opam repositories the lock is solved against, in search-priority order: oxcaml
    # first, then upstream opam-repository (oxcaml is an overlay, not a full fork — leaf
    # packages come from upstream). dune-workspace.pkg pins them to the same revs, and the
    # build checks that (`nix run .#update-dune-lock` keeps them in step). They are inputs
    # rather than just URLs in the workspace because the lock does not carry everything
    # the opam files say — see `subpathOf` in nix/dune-lock/default.nix.
    opam-repository = {
      url = "github:ocaml/opam-repository";
      flake = false;
    };
    oxcaml-opam = {
      url = "github:oxcaml/opam-repository/main";
      flake = false;
    };
  };

  nixConfig = {
    extra-substituters = [ "https://cache.fu.io" ];
    extra-trusted-public-keys = [
      "georgyo-1:2yY6X+H3y0xp9e94WQsjXlWNDX2ElWWrp5P89pQ9zPM="
    ];
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      opam-repository,
      oxcaml-opam,
    }:
    # x86_64-linux is the verified system. aarch64-linux is declared but not yet
    # CI-verified (CI only has an x86_64 runner, so nothing builds it or pushes it to the
    # binary cache). darwin would need separate work — add systems here once verified.
    flake-utils.lib.eachSystem [ "x86_64-linux" "aarch64-linux" ] (
      system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        lib = nixpkgs.lib;

        # The opam repositories, in the order dune-workspace.pkg lists them. `name` is the
        # flake input's name, `url` the one the workspace file uses for it.
        opamRepos = [
          {
            name = "oxcaml-opam";
            src = oxcaml-opam;
            url = "git+https://github.com/oxcaml/opam-repository";
          }
          {
            name = "opam-repository";
            src = opam-repository;
            url = "git+https://github.com/ocaml/opam-repository";
          }
        ];

        # Every locked package as a derivation, plus the dune they are built with
        # (`duneLock.dune`) and the project's direct dependencies (`duneLock.projectDeps`,
        # read from dune-project). See docs/dune-lock-nix.md.
        duneLock = import ./nix/dune-lock {
          inherit pkgs lib system;
          lockDir = ./dune-pkg.lock;
          duneProject = ./dune-project;
          inherit opamRepos;
          overrides = import ./nix/dune-lock/overrides.nix { inherit pkgs; };
        };

        # Direct build inputs: dune and the packages dune-project depends on. Each
        # package propagates its dependencies, so the whole closure (bonsai, incremental,
        # ppxlib, …) ends up on OCAMLPATH.
        deps = duneLock.projectDeps;

        # Every output of every package the build depends on, so that the install can
        # collect the licence files those packages ship (see extjs/third-party-notices.sh).
        # Their `doc` outputs are not in the build closure (dev propagates out only), so
        # this walks the lock's dependency graph rather than the store's references.
        licenseClosure = pkgs.closureInfo {
          rootPaths = lib.concatMap (d: map (o: d.${o}) (d.outputs or [ "out" ])) duneLock.projectClosure;
        };

        avalon-bonsai = pkgs.stdenv.mkDerivation {
          pname = "avalon-bonsai";
          version = "0.1.0";
          src = self;
          buildInputs = deps;

          buildPhase = ''
            runHook preBuild
            export HOME=$TMPDIR
            export DUNE_CACHE=disabled
            dune build --profile release bin/main.bc.js bin/index.html
            # bin/dune links in js_of_ocaml's default direct style (no --effects), which
            # compiles every effect primitive to a stub that raises this Failure at
            # runtime. Whole-program dead-code elimination drops the stub's message from
            # the release bundle unless some linked code can reach it, so its presence
            # means a dependency started using OCaml effect handlers. Only valid on the
            # release bundle (the dev bundle always carries the string), and it keys on
            # a jsoo runtime message: if jsoo rewords it, this passes silently.
            if grep -qF 'Effect handlers are not supported' _build/default/bin/main.bc.js; then
              echo 'main.bc.js can reach an OCaml effect handler, which the direct-style' >&2
              echo 'build does not support: add --effects cps to the jsoo flags in bin/dune.' >&2
              exit 1
            fi
            runHook postBuild
          '';

          doCheck = true;
          checkPhase = ''
            runHook preCheck
            dune runtest test
            # Dev-profile type-check of every library and executable. The release build
            # above leaves ordinary warnings (non-exhaustive matches, …; the dune files
            # make only 70 and the unused-code set fatal in every profile) non-fatal,
            # while the plain `dune build` developers run makes them errors, so
            # without this a warning can land on master and break everyone's dev build.
            # Must stay `@check`: a bare `dune build` here would overwrite
            # _build/default/bin/main.bc.js with the dev bundle that installPhase ships.
            dune build @check
            # The (package …) stanza in dune-project exists only for its `depends`; a bare
            # `dune build` also builds its install file, which nothing above does, and
            # which fails if the stanza loses its (allow_empty).
            dune build avalon-bonsai.install
            runHook postCheck
          '';

          # The product is the static client bundle: the JS plus everything in web/
          # (index.html and favicon.ico, which the rule in bin/dune also copies into
          # _build/default/bin; a new web/ asset must be added to that rule too, or it
          # ships on Pages but 404s under tests/e2e/serve.cjs).
          installPhase = ''
            runHook preInstall
            # The dev-profile commands in checkPhase share _build with the release build.
            # They do not rebuild the bundle today; refuse to ship it if that ever changes
            # (release is ~2 MB, dev is over 50 MB).
            size=$(stat -c %s _build/default/bin/main.bc.js)
            if [ "$size" -ge 10000000 ]; then
              echo "main.bc.js is $size bytes: that is not the release bundle" >&2
              exit 1
            fi
            mkdir -p $out
            cp _build/default/bin/main.bc.js $out/main.bc.js
            cp -r web/. $out/
            runHook postInstall
          '';

          # main.bc.js contains a lot of third-party code and none of its licence notices
          # (js_of_ocaml strips comments). Ship them beside it: this writes
          # $out/THIRD_PARTY_NOTICES.txt from the committed notices of the vendored JS
          # bundles and every licence file the OCaml dependency closure installs, and
          # prepends a one-line pointer to main.bc.js. It fails the build if a notice it
          # expects is missing.
          postInstall = ''
            bash extjs/third-party-notices.sh ${licenseClosure}/store-paths $out
          '';

          # Nothing above parses or loads the bundle, and js_of_ocaml can print an
          # embedded shim into invalid JavaScript while exiting 0 — the page is then
          # blank. So syntax-check the installed file (the exact one CI deploys) and
          # load it in Node far enough to see both embedded shims run; see
          # tests/smoke/bundle.cjs. Needs no network.
          doInstallCheck = true;
          nativeInstallCheckInputs = [ pkgs.nodejs ];
          installCheckPhase = ''
            runHook preInstallCheck
            node --check $out/main.bc.js
            node tests/smoke/bundle.cjs $out/main.bc.js
            runHook postInstallCheck
          '';
        };

        # helloworld/: a native executable on Core, built and installed as
        # bin/helloworld.exe. It shows the dune-lock toolchain links native code.
        helloworld = pkgs.stdenv.mkDerivation {
          pname = "avalon-bonsai-helloworld";
          inherit (avalon-bonsai) version src buildInputs;
          buildPhase = ''
            runHook preBuild
            export HOME=$TMPDIR
            export DUNE_CACHE=disabled
            dune build --profile release helloworld/helloworld.exe
            runHook postBuild
          '';
          doCheck = true;
          checkPhase = ''
            runHook preCheck
            ./_build/default/helloworld/helloworld.exe | grep -F 'Hello, world!'
            runHook postCheck
          '';
          installPhase = ''
            runHook preInstall
            install -Dm755 _build/default/helloworld/helloworld.exe $out/bin/helloworld.exe
            runHook postInstall
          '';
          meta.mainProgram = "helloworld.exe";
        };

        # The scene harness (harness/): the real UI mounted on fabricated models, which
        # tests/e2e/fixture.cjs walks through. A test tool, never part of the deployed site.
        harness = pkgs.stdenv.mkDerivation {
          pname = "avalon-bonsai-harness";
          inherit (avalon-bonsai) version src buildInputs;
          buildPhase = ''
            runHook preBuild
            export HOME=$TMPDIR
            export DUNE_CACHE=disabled
            dune build --profile release harness/main.bc.js harness/index.html
            runHook postBuild
          '';
          installPhase = ''
            runHook preInstall
            mkdir -p $out
            cp _build/default/harness/main.bc.js _build/default/harness/index.html $out/
            runHook postInstall
          '';
        };

        # The hermetic browser suites (tests/e2e/README.md): fixture.cjs on the harness and
        # offline.cjs on the bundle that gets deployed, in Chromium and in WebKit. WebKit is
        # the engine that, like Safari, has no native Temporal, so it is what runs the
        # bundled polyfill. nixpkgs' playwright-driver is the playwright-core package, and
        # playwright-driver.browsers the browser builds that version drives. The build
        # sandbox has no network, on top of the suites' own guards.
        e2e =
          pkgs.runCommand "avalon-bonsai-e2e"
            {
              nativeBuildInputs = [ pkgs.nodejs ];
              PLAYWRIGHT = pkgs.playwright-driver;
              PLAYWRIGHT_BROWSERS_PATH = pkgs.playwright-driver.browsers;
              PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "true";
              HARNESS_DIR = harness;
              BUNDLE_DIR = avalon-bonsai;
              # The sandbox has no fonts: without any, text has no size, and Playwright
              # takes it for hidden. Roboto is the face index.html loads from Google Fonts
              # (stubbed out in these runs); DejaVu covers the glyphs it lacks. With DejaVu
              # alone, WebKit gives some inline text a zero-height box.
              FONTCONFIG_FILE = pkgs.makeFontsConf {
                fontDirectories = [
                  pkgs.roboto
                  pkgs.dejavu_fonts
                ];
              };
              # WebKit (WPE) cannot start without an EGL display, and the sandbox has no
              # GPU: point libglvnd at Mesa, which renders in software.
              __EGL_VENDOR_LIBRARY_FILENAMES = "${pkgs.mesa}/share/glvnd/egl_vendor.d/50_mesa.json";
              LIBGL_DRIVERS_PATH = "${pkgs.mesa}/lib/dri";
              GBM_BACKENDS_PATH = "${pkgs.mesa}/lib/gbm";
              LIBGL_ALWAYS_SOFTWARE = "1";
            }
            ''
              export HOME=$TMPDIR
              for engine in chromium webkit; do
                BROWSER=$engine node ${self}/tests/e2e/fixture.cjs
                BROWSER=$engine node ${self}/tests/e2e/offline.cjs
              done
              touch $out
            '';

        # Re-solve the lock: `nix run .#update-dune-lock`. Pins the repositories in
        # dune-workspace.pkg to the revs flake.lock has for the two opam inputs (so a
        # `nix flake update` is followed by a lock that matches, which the build insists
        # on), then runs `dune pkg lock` with the dune the lock itself builds. Needs the
        # network: dune clones both repositories into ~/.cache/dune. CI runs it and fails
        # on any resulting diff, so a stale lock cannot land.
        #
        # A flake app rather than a checked-in script: `nix run` pins the tools it needs
        # (git, the locked dune) instead of trusting whatever is on PATH, and
        # writeShellApplication shellchecks it. It resolves the repo root with `git
        # rev-parse` rather than $0: under `nix run`, $0 is a store path, and the cwd is
        # wherever the caller happened to be.
        update-dune-lock = pkgs.writeShellApplication {
          name = "update-dune-lock";
          meta.description = "Pin the opam repos to flake.lock's revs and re-run dune pkg lock";
          runtimeInputs = [
            pkgs.git
            duneLock.dune
          ];
          text = ''
            root=$(git rev-parse --show-toplevel)
            if [ ! -e "$root/flake.nix" ]; then
              echo "$0: $root does not look like the avalon-bonsai checkout" >&2
              exit 1
            fi
            cd "$root"

            # Generated from `opamRepos` in flake.nix — one `URL#REV` per repository.
            ${lib.concatMapStrings (r: ''
              if ! grep -qF ${lib.escapeShellArg "${r.url}#"} dune-workspace.pkg; then
                echo "$0: dune-workspace.pkg has no repository ${r.url}" >&2
                exit 1
              fi
              sed -i -E ${lib.escapeShellArg "s|${lib.escapeRegex r.url}#[0-9a-f]+|${r.url}#${r.src.rev}|"} dune-workspace.pkg
            '') opamRepos}

            # dune rewrites the directory in place; start from nothing so a package that
            # left the solution does not linger (git has the previous contents).
            rm -rf dune-pkg.lock
            dune pkg lock --workspace dune-workspace.pkg dune-pkg.lock
          '';
        };
      in
      {
        packages = {
          default = avalon-bonsai;
          avalon-bonsai = avalon-bonsai;
          inherit harness helloworld;
          # Every locked package, one tree of symlinks: builds (and caches) the whole
          # toolchain in one go.
          deps = duneLock.all;
        };

        apps.update-dune-lock = {
          type = "app";
          program = lib.getExe update-dune-lock;
          inherit (update-dune-lock) meta;
        };

        # `nix flake check` builds the bundle, runs the unit tests, type-checks every
        # library and executable in the dev profile, and smoke-loads the bundle in Node
        # (default); then runs the hermetic browser suites against it (e2e).
        checks = {
          default = avalon-bonsai;
          inherit e2e helloworld;
        };

        devShells.default = pkgs.mkShell {
          inputsFrom = [ avalon-bonsai ];
        };

        # The locked packages one by one (`nix build .#dune-lock-pkgs.zarith`), plus the
        # dune they are built with (`.#dune-lock-pkgs.dune`).
        legacyPackages.dune-lock-pkgs = duneLock.packages;

        formatter = pkgs.nixfmt-tree;
      }
    );
}
