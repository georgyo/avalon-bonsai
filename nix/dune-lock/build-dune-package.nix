# nixpkgs' buildDunePackage (pkgs/build-support/ocaml/dune.nix), fed the dune-lock
# toolchain (the lock's compiler, ocamlfind and dune) instead of nixpkgs' OCaml. Same
# arguments and defaults: `dune build -p <pname>`, `dune runtest -p <pname>`, `dune
# install`, outputs out/dev/man/doc, strictDeps. The libraries go in buildInputs (the
# lock's packages, e.g. `duneLock.projectDeps`); programs a build runs, such as
# js_of_ocaml, in nativeBuildInputs. See "buildDunePackage" in docs/dune-lock-nix.md for
# why each shim below exists.
{
  pkgs,
  lib,
  duneLock,
}:
let
  inherit (duneLock) packages;

  # The lock's compiler package (`(ocaml ocaml-variants)` in lock.dune), version
  # 5.4.0+ox: it propagates oxcaml-compiler, the real compiler. buildDunePackage reads
  # ocaml.version (the derivation name, the minimalOCamlVersion check, OCAMLFIND_DESTDIR)
  # and takes ocaml.meta.platforms as the package's default meta.platforms, which the
  # lock's derivations do not set: give it the platforms the lock is solved for. meta does
  # not enter the derivation, so this is the same store path as the lock's package.
  ocaml = packages.ocaml-variants.overrideAttrs (old: {
    meta = (old.meta or { }) // {
      platforms = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
    };
  });

  # See host-env-hook.sh: the lock's setup hook, registered for buildInputs as well under
  # strictDeps.
  hostEnvHook = pkgs.makeSetupHook {
    name = "dune-lock-host-env-hook";
    substitutions.duneLockSetupHook = ./setup-hook.sh;
  } ./host-env-hook.sh;

  # The nixpkgs function, with its toolchain arguments replaced. `duneVersion` picks
  # dune_2 or dune_3; the lock has one dune, a 3.x.
  buildDunePackage = pkgs.ocamlPackages.buildDunePackage.override {
    inherit ocaml;
    findlib = packages.ocamlfind;
    dune_3 = duneLock.dune;
    dune_2 = throw "dune-lock: the lock builds dune ${duneLock.dune.version}; duneVersion \"2\" is not available";
  };
in
lib.extendMkDerivation {
  constructDrv = buildDunePackage;
  extendDrvArgs = _finalAttrs: args: {
    nativeBuildInputs = (args.nativeBuildInputs or [ ]) ++ [ hostEnvHook ];
    # buildDunePackage installs libraries into <dev>/lib/ocaml/<version>/site-lib, where
    # nixpkgs' findlib hook looks for them. The lock's packages, and its setup hook, use
    # <dev>/lib: install there, so that what this builds is found the same way. Runs
    # after buildDunePackage's own postHook export. DUNE_CACHE as in the lock's own
    # builds: the sandbox's $HOME is not writable, and dune says so on every command.
    postHook = ''
      export OCAMLFIND_DESTDIR="''${!outputDev}/lib"
      export DUNE_CACHE=disabled
    ''
    + (args.postHook or "");
  };
}
