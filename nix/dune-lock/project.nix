# buildDuneProject: build packages of this dune project (the `(package …)` stanzas of
# dune-project) against the locked toolchain, the way nixpkgs' `buildDunePackage`
# (pkgs/build-support/ocaml/dune.nix) builds an opam package against nixpkgs' OCaml:
#
#   buildPhase    dune build -p PKGS -j $NIX_BUILD_CORES      (the release profile)
#   checkPhase    dune runtest -p PKGS -j $NIX_BUILD_CORES    (doCheck, off by default)
#   installPhase  dune install --prefix $out --libdir … PKGS
#
# PKGS is `duneProjectPackages`, `[ pname ]` unless given; each must be a package of
# dune-project. The build inputs are dune and the project's direct dependencies from the
# lock (`projectDeps`: the union of every package's `depends`, with their closures
# propagated), plus any `buildInputs` given. Everything else is passed to
# stdenv.mkDerivation, so the phases take the usual pre/post hooks and can be replaced
# outright.
#
# Outputs are those of the lock packages and of buildDunePackage: `out` (bin/, sbin/,
# etc/, share/), `dev` (lib/), `man` (share/man) and `doc` (share/doc), every one created
# even when empty. Not only for libraries: dune installs lib/<pkg>/META,
# lib/<pkg>/dune-package and doc/<pkg>/README* for every package, binary- or data-only
# ones included, and `out` would otherwise ship them (a site would deploy a lib/ and a
# README). Override `outputs` to change that.
#
# `duneInstallDirs` replaces the directory given for any of `dune install`'s
# --prefix/--bindir/--sbindir/--libdir/--libexecdir/--datadir/--etcdir/--mandir/--docdir
# flags (bash expressions, keyed by the flag's name without dashes). A static site
# installed into dune's `share_root` section, for instance, lands at the root of `out`
# with `duneInstallDirs.datadir = "$out"`.
{
  lib,
  stdenv,
  # Every package name dune-project declares, and the build inputs of the project
  # (dune plus the direct dependencies); see default.nix.
  projectPackages,
  projectDeps,
}:
lib.extendMkDerivation {
  constructDrv = stdenv.mkDerivation;
  # An attrset: not a valid environment variable. It shapes installPhase and nothing
  # else.
  excludeDrvArgNames = [ "duneInstallDirs" ];
  extendDrvArgs =
    finalAttrs:
    {
      pname,
      version,
      duneProjectPackages ? [ pname ],
      duneInstallDirs ? { },
      buildInputs ? [ ],
      ...
    }@args:
    let
      # Read through finalAttrs, so an overrideAttrs of duneProjectPackages reaches the
      # phases.
      packages =
        let
          ps = finalAttrs.duneProjectPackages;
          unknown = builtins.filter (p: !(lib.elem p projectPackages)) ps;
        in
        if ps == [ ] then
          throw "buildDuneProject: ${pname}: duneProjectPackages is empty"
        else if unknown != [ ] then
          throw "buildDuneProject: ${pname}: ${toString unknown} not among dune-project's packages (${toString projectPackages})"
        else
          ps;
      commaPackages = lib.concatStringsSep "," packages;

      # The same layout as the lock packages (prefixVarOf in default.nix, and
      # dl_install_file): libraries, and libexec with them, in dev; programs and data in
      # out; man pages and documentation in man and doc.
      installDirs = {
        prefix = "$out";
        bindir = "\${!outputBin}/bin";
        sbindir = "\${!outputBin}/sbin";
        libdir = "\${!outputDev}/lib";
        libexecdir = "\${!outputDev}/lib";
        datadir = "$out/share";
        etcdir = "$out/etc";
        mandir = "\${!outputMan}/share/man";
        docdir = "\${!outputDoc}/share/doc";
      }
      // lib.mapAttrs (
        n: v:
        if
          lib.elem n [
            "prefix"
            "bindir"
            "sbindir"
            "libdir"
            "libexecdir"
            "datadir"
            "etcdir"
            "mandir"
            "docdir"
          ]
        then
          v
        else
          throw "buildDuneProject: ${pname}: duneInstallDirs.${n} is not a dune install directory"
      ) duneInstallDirs;
      installFlags = lib.concatStrings (lib.mapAttrsToList (n: v: " --${n} \"${v}\"") installDirs);
    in
    {
      inherit duneProjectPackages;

      outputs =
        args.outputs or [
          "out"
          "dev"
          "man"
          "doc"
        ];

      buildInputs = projectDeps ++ buildInputs;

      # dune's shared cache lives under $HOME (and would be outside the sandbox anyway).
      DUNE_CACHE = args.DUNE_CACHE or "disabled";

      buildPhase =
        args.buildPhase or ''
          runHook preBuild
          export HOME=$TMPDIR
          dune build -p ${commaPackages} -j $NIX_BUILD_CORES
          runHook postBuild
        '';

      checkPhase =
        args.checkPhase or ''
          runHook preCheck
          dune runtest -p ${commaPackages} -j $NIX_BUILD_CORES
          runHook postCheck
        '';

      installPhase =
        args.installPhase or ''
          runHook preInstall
          dune install${installFlags} ${lib.concatStringsSep " " packages}
          # Not every package installs something into each output.
          for output in $(getAllOutputNames); do
            mkdir -p "''${!output}"
          done
          runHook postInstall
        '';
    };
}
