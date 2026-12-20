# Per-package adjustments to the derivations nix/dune-lock generates from the lock:
# what a package's recipe assumes about the machine that the Nix sandbox does not
# provide. Keyed by package name; each value maps the generated derivation to the one
# to use. Keep this list short and each entry justified — the lock is the source of
# truth for everything else.
{ pkgs }:
{
  # Same two fixes as the opam-nix overlay in flake.nix: the OxCaml Makefiles hardcode
  # `SHELL = /usr/bin/env bash` (no /usr/bin/env in the sandbox), and `make install`
  # shells out to rsync (which conf-rsync's depext does bring; the sed is the real fix).
  oxcaml-compiler =
    drv:
    drv.overrideAttrs (old: {
      nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ pkgs.rsync ];
      postPatch = (old.postPatch or "") + ''
        find . -name 'Makefile*' -type f \
          -exec sed -i 's@^SHELL *= */usr/bin/env bash@SHELL = bash@' {} +
      '';
    });

  # findlib installs `topfind` into the compiler's standard library directory unless
  # the compiler is "preinstalled" (the lock's `-no-topfind` condition). Here the
  # compiler is another read-only store path, so install it into ocamlfind's own
  # lib/toplevel and export that on OCAMLTOP_INCLUDE_PATH, which the toplevel searches
  # for `#use "topfind"` (topkg's `ocaml pkg/pkg.ml` needs it).
  ocamlfind =
    drv:
    drv.overrideAttrs (old: {
      preInstall = (old.preInstall or "") + ''
        sed -i "s|^OCAML_CORE_STDLIB=.*|OCAML_CORE_STDLIB=$out/lib/toplevel|" Makefile.config
      '';
      postInstall = (old.postInstall or "") + ''
        dl_env_line += OCAMLTOP_INCLUDE_PATH "$out/lib/toplevel"
      '';
    });
}
