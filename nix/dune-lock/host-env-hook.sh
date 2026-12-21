# Put in nativeBuildInputs by nix/dune-lock/build-dune-package.nix (nixpkgs'
# buildDunePackage on the dune-lock toolchain).
#
# setup-hook.sh registers its env hook only once, at the host offset of the first
# dune-lock package stdenv sources. buildDunePackage sets strictDeps, and stdenv sources
# the build-time inputs first: the compiler, dune and ocamlfind, at offset -1. So the hook
# only ever sees nativeBuildInputs, and the libraries in buildInputs (offset 0) never get
# onto OCAMLPATH. Register it for the host-side inputs too, which is what nixpkgs' findlib
# hook does with addOCamlPath (`addEnvHooks "$targetOffset"` from a nativeBuildInput).
# Without strictDeps (mkShell's inputsFrom) stdenv runs every env hook on every input
# anyway, so there is nothing to add.
if ! declare -F dlAddPackageToEnv > /dev/null; then
  # shellcheck disable=SC1091
  source @duneLockSetupHook@
fi
if [ -n "${strictDeps-}" ]; then
  # shellcheck disable=SC2154 # set by stdenv while it sources setup hooks
  addEnvHooks "$targetOffset" dlAddPackageToEnv
fi
