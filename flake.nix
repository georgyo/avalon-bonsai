{
  description = "avalon-bonsai — OxCaml Bonsai web client (hermetic opam-nix build)";

  # OxCaml (ocaml-variants.5.4.0+ox) and the Jane Street Bonsai preview packages are not in
  # nixpkgs — they live only in github.com/oxcaml/opam-repository. So we build hermetically
  # with opam-nix, resolving against those opam repos (opam's real solver handles the
  # `{post}` patch-guard disjunctions that defeat dune's own package manager). The compiler
  # is built from source; expect a slow first build unless a binary cache is configured
  # (`nixConfig` below adds the one CI pushes to).
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    opam-nix = {
      # A fork of tweag/opam-nix (branch `dev`) carrying four features this build needs,
      # each of which used to be an out-of-tree hack here: the opam2json conversions of a
      # query are batched into one derivation (fast materialization), `resolveArgs
      # .solver-timeout` raises OPAMSOLVERTIMEOUT, `materialize` records the repositories
      # it resolved against so `materializedDefsToScope` can reject a stale resolution,
      # and `opam-nix-pin-git-refs` pins the git sources of package-defs.json. flake.lock
      # pins the exact rev, so `dev` moving does not affect reproducibility.
      url = "github:georgyo/opam-nix/dev";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    flake-utils.url = "github:numtide/flake-utils";

    # The opam repositories the local 5.4.0+ox switch uses, pinned as flake inputs so the
    # resolution is reproducible. Order = search priority: oxcaml first, then upstream
    # opam-repository (oxcaml is an overlay, not a full fork — leaf packages come from
    # upstream). package-defs.json records this list, in order, and the build checks it —
    # see the `scope` binding.
    opam-repository = {
      url = "github:ocaml/opam-repository";
      flake = false;
    };
    oxcaml-opam = {
      url = "github:oxcaml/opam-repository/main";
      flake = false;
    };
    opam-nix.inputs.opam-repository.follows = "opam-repository";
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
      opam-nix,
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
        on = opam-nix.lib.${system};

        # The opam repositories to resolve against, in search-priority order. Each entry
        # carries the flake input's NAME as well as its source, so the lock helper below
        # can look their revs up in flake.lock without a second, hand-maintained list of
        # names — keeping those two in sync by hand is what left a phantom
        # `oxcaml-opam-dev null` line in package-defs.lock after that input was dropped.
        opamRepos = [
          {
            name = "oxcaml-opam";
            src = oxcaml-opam;
          }
          {
            name = "opam-repository";
            src = opam-repository;
          }
        ];
        repos = map (r: r.src) opamRepos;

        # The OxCaml compiler plus every library the dune files reference. "*" lets opam pick
        # the matching preview versions from the oxcaml repos.
        query = {
          ocaml-variants = "5.4.0+ox";
          # `latest` is the oxcaml repo's marker for the current OxCaml release (it pins
          # `oxcaml-compiler` to it); older compilers resolve it to `archived`, against which
          # the repo's +ox package patches are no longer kept compatible. Requiring it turns
          # the next compiler move into a solver error instead of a broken package build.
          oxcaml = "latest";
          # Unpinned since OxCaml 5.4: the oxcaml repo requires upstream dune >= 3.24.2
          # (the 5.4 sources declare `(lang dune 3.23)`), and ppx_css 133.03's css_inliner
          # basenames its input, so dune 3.24's `./`-prefixed `%{deps}` (ocaml/dune#15156)
          # no longer breaks bonsai_web.
          dune = "*";
          core = "*";
          bonsai = "*";
          bonsai_web = "*";
          bonsai_web_components = "*";
          virtual_dom = "*";
          js_of_ocaml = "*";
          js_of_ocaml-ppx = "*";
          js_of_ocaml-compiler = "*";
          ppx_jane = "*";
          ppx_css = "*";
          ppx_html = "*";
          ppx_inline_test = "*";
        };

        # Resolving the query against the large oxcaml opam repo runs opam's solver for
        # >60s, which trips opam's default 60s OPAMSOLVERTIMEOUT on a slow machine — hence
        # `resolveArgs.solver-timeout`. So we MATERIALIZE the resolution: run the solver
        # once locally and commit its output (package-defs.json). CI then reads that file
        # via materializedDefsToScope and never runs the solver at all. Regenerate with:
        #   nix run .#update-package-defs
        #
        # Only defined on x86_64-linux: evaluating it runs the opam solver via
        # import-from-derivation (exactly what materialization exists to avoid), and the
        # aarch64-linux variant cannot even build on an x86_64 host.
        materialize =
          if system == "x86_64-linux" then
            on.materialize {
              inherit repos;
              resolveArgs.solver-timeout = 300;
              # Recorded in package-defs.json as `__opam_nix_regen`, which is what
              # opam-nix's own `opam-nix-regen` runs and what its error messages quote.
              regenCommand = [
                "nix"
                "run"
                ".#update-package-defs"
              ];
            } query
          else
            null;

        # The regen helpers are flake apps rather than checked-in shell scripts: `nix run`
        # pins the tools they need (jq, git) instead of trusting whatever is on PATH, they
        # get shellcheck'd at build time by writeShellApplication, and `nix run
        # .#update-package-defs` is a stable name for `__opam_nix_regen` to point at.
        #
        # Both resolve the repo root with `git rev-parse` rather than $0: under `nix run`,
        # $0 is a store path, and the cwd is wherever the caller happened to be.
        cdRepoRoot = ''
          root=$(git rev-parse --show-toplevel)
          if [ ! -e "$root/flake.nix" ]; then
            echo "$0: $root does not look like the avalon-bonsai checkout" >&2
            exit 1
          fi
          cd "$root"
        '';

        # Records the flake.lock revs of the opam repos that the committed
        # package-defs.json was materialized against. CI re-runs this and diffs, so a
        # flake update that forgets to re-materialize fails loudly. (opam-nix records the
        # same provenance inside package-defs.json, but the check built on it is not
        # portable — see the `scope` binding below.)
        update-package-defs-lock = pkgs.writeShellApplication {
          name = "update-package-defs-lock";
          meta.description = "Record the opam repo revs package-defs.json was materialized against";
          runtimeInputs = [
            pkgs.jq
            pkgs.git
          ];
          text = ''
            ${cdRepoRoot}

            # Generated from `opamRepos` in flake.nix — never edit this list by hand.
            repos=(${lib.concatStringsSep " " (map (r: lib.escapeShellArg r.name) opamRepos)})

            # Build the contents first and move them into place only on success: writing
            # the loop straight into package-defs.lock would truncate the committed file
            # before a missing input could abort the run.
            tmp=$(mktemp)
            trap 'rm -f "$tmp"' EXIT

            for name in "''${repos[@]}"; do
              rev=$(jq -r --arg n "$name" '.nodes[$n].locked.rev // empty' flake.lock)
              if [ -z "$rev" ]; then
                echo "$0: '$name' has no locked rev in flake.lock." >&2
                exit 1
              fi
              echo "$name $rev"
            done > "$tmp"

            mv "$tmp" package-defs.lock
            trap - EXIT

            echo "wrote package-defs.lock:"
            cat package-defs.lock
          '';
        };

        # Re-materialize the opam resolution after bumping the opam repo flake inputs: runs
        # the solver (via `nix build .#materialize`, the only step that ever runs it),
        # copies the result over package-defs.json, pins any git source in it that names a
        # branch rather than a commit (pure evaluation cannot fetch those; nothing needs it
        # today, so it normally reports "nothing to pin"), then refreshes package-defs.lock.
        #
        # The order is load-bearing: the store output is read-only, so it has to be copied
        # before it can be pinned, and pinning has to happen before any `nix build
        # .#default`.
        update-package-defs = pkgs.writeShellApplication {
          name = "update-package-defs";
          meta.description = "Re-run the opam solver and rewrite package-defs.json (+ .lock)";
          runtimeInputs = [ pkgs.git ];
          text = ''
            ${cdRepoRoot}

            out=$(nix build .#materialize --no-link --print-out-paths)
            cp "$out" package-defs.json
            chmod u+w package-defs.json
            ${opam-nix.packages.${system}.opam-nix-pin-git-refs}/bin/opam-nix-pin-git-refs \
              package-defs.json
            echo "wrote package-defs.json"
            ${lib.getExe update-package-defs-lock}
          '';
        };

        # NOTE: the staleness check is deliberately NOT enabled — passing `repos` here
        # would make `materializedDefsToScope` compare them against the repositories
        # package-defs.json was materialized against (recorded in it as
        # `__opam_nix_repos`). It false-positives across Nix implementations: opam-nix
        # identifies a repository by its store path, and Determinate Nix (which CI
        # installed at the time, via DeterminateSystems/nix-installer-action) resolved these
        # two inputs to different store paths than upstream Nix did locally, for
        # byte-identical content — same `narHash` in flake.lock, different `<hash>-source`.
        # Enabling it turned every CI build into "the materialized package definitions are
        # stale" (run 30162609745). CI has since moved to upstream Nix
        # (NixOS/nix-installer-action), but the check would still false-positive for anyone
        # evaluating with Determinate Nix. Re-enable with `{ inherit repos; }` once opam-nix
        # identifies repositories by something implementation-independent. The file still
        # records the identities; nothing reads them. Staleness is guarded by
        # package-defs.lock instead — see the update-package-defs-lock flake app.
        scope = (on.materializedDefsToScope { } ./package-defs.json).overrideScope overlay;

        # opam 2.1's `x-subpath` field builds a package from a subdirectory of its source
        # archive; opam-nix ignores it and builds from the archive root. OxCaml 5.4 ships
        # js_of_ocaml and merlin inside the compiler monorepo (`external/js_of_ocaml`,
        # `external/merlin`), so without this their builds trip over the monorepo's
        # top-level dune files ("File duneconf/dirs-to-ignore.inc doesn't exist"). Every
        # resolved package carrying the field gets its source root moved to that
        # subdirectory, so this follows re-materializations without a hand-kept list.
        subpathOverlay =
          final: prev:
          lib.mapAttrs
            (
              name: def:
              prev.${name}.overrideAttrs (_: {
                setSourceRoot = ''sourceRoot="$(echo */${def."x-subpath"})"'';
              })
            )
            (
              lib.filterAttrs (name: def: lib.isAttrs def && def ? "x-subpath" && prev ? ${name}) (
                lib.importJSON ./package-defs.json
              )
            );

        overlay = lib.composeExtensions subpathOverlay (
          final: prev: {
            # The OxCaml compiler build assumes a couple of things the pure Nix sandbox lacks:
            #   - its Makefiles hardcode `SHELL = /usr/bin/env bash` (no /usr/bin/env in sandbox);
            #   - its `install` target shells out to `rsync` (not in the default stdenv).
            oxcaml-compiler = prev.oxcaml-compiler.overrideAttrs (oa: {
              nativeBuildInputs = (oa.nativeBuildInputs or [ ]) ++ [ pkgs.rsync ];
              postPatch = (oa.postPatch or "") + ''
                find . -name 'Makefile*' -type f \
                  -exec sed -i 's@^SHELL *= */usr/bin/env bash@SHELL = bash@' {} +
              '';
            });
          }
        );

        # Direct build inputs; opam-nix propagates each package's transitive deps, so the
        # whole closure (bonsai, incremental, ppxlib, …) ends up on OCAMLPATH.
        deps = with scope; [
          ocaml-variants
          dune
          core
          bonsai
          bonsai_web
          bonsai_web_components
          virtual_dom
          js_of_ocaml
          js_of_ocaml-ppx
          js_of_ocaml-compiler
          ppx_jane
          ppx_css
          ppx_html
          ppx_inline_test
        ];

        # Every store path the build depends on, so that the install can collect the
        # licence files those packages ship (see extjs/third-party-notices.sh).
        licenseClosure = pkgs.closureInfo { rootPaths = deps; };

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

        # The second toolchain: the same dependencies, resolved by `dune pkg lock` into
        # dune-pkg.lock/ and built from that lock by nix/dune-lock, one derivation per
        # package (the compiler included). It shares nothing with the opam-nix scope
        # above; `nix build .#default` is unaffected. See docs/dune-lock-nix.md.
        duneLock = import ./nix/dune-lock {
          inherit pkgs lib system;
          lockDir = ./dune-pkg.lock;
          duneProject = ./dune-project;
          inherit opamRepos;
          overrides = import ./nix/dune-lock/overrides.nix { inherit pkgs; };
        };

        # The client bundle built against the dune-lock toolchain: the same derivation
        # as avalon-bonsai with its inputs swapped, so the two builds stay comparable.
        avalon-bonsai-dune-lock =
          let
            closure = pkgs.closureInfo { rootPaths = duneLock.projectDeps; };
          in
          avalon-bonsai.overrideAttrs (_: {
            pname = "avalon-bonsai-dune-lock";
            buildInputs = duneLock.projectDeps;
            postInstall = ''
              bash extjs/third-party-notices.sh ${closure}/store-paths $out
            '';
          });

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
      in
      {
        packages = {
          default = avalon-bonsai;
          avalon-bonsai = avalon-bonsai;
          inherit harness;

          # The dune-lock toolchain (nix/dune-lock, docs/dune-lock-nix.md): the bundle
          # built against it, and every locked package in one tree. Single packages are
          # under legacyPackages: `nix build .#dune-lock-pkgs.zarith`.
          dune-lock = avalon-bonsai-dune-lock;
          dune-lock-deps = duneLock.all;

          # A git source whose fragment is a branch rather than an explicit sha1 cannot be
          # fetched in pure evaluation mode, which would defeat materialization. This
          # script rewrites any such source in package-defs.json to the commit it resolves
          # to. Nothing needs it as of the 5.2.0minus38 oxcaml repo (zarith, which used to,
          # now resolves to a tarball), so it is a no-op guard: `nix run
          # .#update-package-defs` runs it after every re-materialization and CI asserts
          # `--check`, so an opam repo bump that reintroduces a branch source is caught
          # instead of breaking the build. Re-exported from the locked opam-nix input so
          # the script and the library that reads its output are always the same rev.
          inherit (opam-nix.packages.${system}) opam-nix-pin-git-refs;
        }
        # `nix run .#update-package-defs` regenerates the committed resolution (e.g. after
        # bumping the opam repo inputs) by building this package, copying it to
        # package-defs.json and pinning its git sources. This is the only step that runs
        # opam's solver; the normal build never does. x86_64-linux only — see the
        # `materialize` binding above.
        // lib.optionalAttrs (system == "x86_64-linux") {
          materialize = pkgs.runCommand "package-defs.json" { } "cp ${materialize} $out";
        };

        # The maintenance commands, replacing what used to be scripts/*.sh.
        apps = {
          update-package-defs-lock = {
            type = "app";
            program = lib.getExe update-package-defs-lock;
            inherit (update-package-defs-lock) meta;
          };
        }
        # Regenerating needs `.#materialize`, which only exists on x86_64-linux.
        // lib.optionalAttrs (system == "x86_64-linux") {
          update-package-defs = {
            type = "app";
            program = lib.getExe update-package-defs;
            inherit (update-package-defs) meta;
          };
        };

        # `nix flake check` builds the bundle, runs the unit tests, type-checks every
        # library and executable in the dev profile, and smoke-loads the bundle in Node
        # (default); then runs the hermetic browser suites against it (e2e).
        checks = {
          default = avalon-bonsai;
          inherit e2e;
        };

        devShells = {
          default = pkgs.mkShell {
            inputsFrom = [ avalon-bonsai ];
          };
          # The same shell on the dune-lock toolchain.
          dune-lock = pkgs.mkShell {
            inputsFrom = [ avalon-bonsai-dune-lock ];
          };
        };

        # The dune-lock packages one by one (`nix build .#dune-lock-pkgs.<name>`), plus
        # the dune they are built with.
        legacyPackages.dune-lock-pkgs = duneLock.packages;

        formatter = pkgs.nixfmt-tree;

      }
    );
}
