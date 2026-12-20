# Installed as nix-support/setup-hook by every package nix/dune-lock builds. stdenv
# sources it for each such package in a dependent's environment, and the hook it
# registers then runs for every input path: the ones that are dune-lock packages get
# their lib/ onto OCAMLPATH (findlib and dune look packages up there), lib/stublibs onto
# CAML_LD_LIBRARY_PATH (bytecode stubs), and their `exported_env` file sourced (the
# environment a package's lock file exports to its dependents).
dlAddPackageToEnv() {
  if [ -d "$1/lib" ]; then
    addToSearchPath OCAMLPATH "$1/lib"
  fi
  if [ -d "$1/lib/stublibs" ]; then
    addToSearchPath CAML_LD_LIBRARY_PATH "$1/lib/stublibs"
  fi
  if [ -f "$1/nix-support/dune-lock-env.sh" ]; then
    # shellcheck disable=SC1091
    source "$1/nix-support/dune-lock-env.sh"
  fi
}

# Every dune-lock package installs this same hook, and stdenv sources each one: register
# the env hook once, or each of N packages would add every input's paths N times
# (OCAMLPATH grew past the kernel's argument size limit around 200 packages).
if [ -z "${dlEnvHookRegistered-}" ]; then
  dlEnvHookRegistered=1
  addEnvHooks "$hostOffset" dlAddPackageToEnv
fi
