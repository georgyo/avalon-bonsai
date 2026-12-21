# Build-time helpers shared by every derivation nix/dune-lock generates. Sourced by the
# build script after stdenv's setup; everything is prefixed dl_ (dune-lock).

# dl_var DIR PKG VAR — a package variable that only exists once the package is built:
# what opam calls a `.config` variable. `write-config.sh` and gen_ocaml_config.ml write
# `<pkg>.config` (opam syntax, `variables { name: value }`) into the build directory, the
# install step keeps it at nix-support/dune-lock/<pkg>.config, and dependents read it
# from there. Strings come back unquoted; booleans as true/false; lists verbatim.
dl_var() {
  local file="$1/nix-support/dune-lock/$2.config" line
  if [ ! -f "$file" ]; then
    echo "dune-lock: %{pkg:$2:$3}: $2 installed no $2.config" >&2
    return 1
  fi
  line=$(sed -n "s/^[[:space:]]*$3: //p" "$file")
  if [ -z "$line" ]; then
    echo "dune-lock: %{pkg:$2:$3}: no variable $3 in $file" >&2
    return 1
  fi
  printf '%s\n' "$line" | sed 's/^"\(.*\)"$/\1/; s/\\"/"/g'
}

# dl_substitute IN OUT — dune's `(substitute in out)`: expand opam-style `%{…}%`
# variables in IN into OUT, and `%%` into `%` (opam's escape). The lock files only ask this of gen_ocaml_config.ml.in,
# which uses `pkg:installed`, `pkg:version` and `pkg:installed?yes:no`; anything else
# is refused rather than guessed. DL_LOCKED_VERSIONS lists "name=version" of every
# locked package: a package not in it is "not installed", with no other variable.
dl_substitute() {
  DL_LOCKED_VERSIONS="$DL_LOCKED_VERSIONS" DL_IN="$1" perl -pe '
    BEGIN {
      %v = map { split /=/, $_, 2 } split / /, $ENV{DL_LOCKED_VERSIONS};
    }
    s/%%|%\{([^}]*)\}%/
      my $e = $1;
      if (!defined $e) { "%" }
      elsif ($e =~ m!^([^:]+):installed\?([^:]*):([^:]*)$!) { exists $v{$1} ? $2 : $3 }
      elsif ($e =~ m!^([^:]+):installed$!) { exists $v{$1} ? "true" : "false" }
      elsif ($e =~ m!^([^:]+):version$!) { exists $v{$1} ? $v{$1} : "" }
      else { die "dune-lock: (substitute): unsupported variable %{$e}% in $ENV{DL_IN}\n" }
    /ge' "$1" > "$2"
}

# dl_env_line OP VAR VALUE — one entry of the package's `exported_env`, appended to the
# file setup-hook.sh sources in every dependent's build. OP is opam's: `+=` and `:=`
# prepend (colon-separated), `=+` and `=:` append. `=` (set) is applied as a prepend
# too: a dependent's environment is assembled from many packages' files in no fixed
# order, and a plain assignment (ocaml's CAML_LD_LIBRARY_PATH) would drop what the
# packages sourced before it added. The only variables set this way are search paths.
dl_env_line() {
  local q
  q=$(printf '%q' "$3")
  case "$1" in
    =|+=|:=) printf 'export %s=%s"${%s:+:$%s}"\n' "$2" "$q" "$2" "$2" ;;
    =+|=:) printf 'export %s="${%s:+$%s:}"%s\n' "$2" "$2" "$2" "$q" ;;
    *)
      echo "dune-lock: exported_env: unknown operator $1" >&2
      return 1
      ;;
  esac >> "${!outputDev}/nix-support/dune-lock-env.sh"
}

# dl_install_file FILE — process an opam `<pkg>.install` file the way dune and opam do
# after the build, into the package's outputs: lib:, stublibs: and toplevel: to dev,
# man: to man, doc: to doc (share/doc/<pkg>, where extjs/third-party-notices.sh collects
# licence files from; opam's own default would be <prefix>/doc/<pkg>), the rest (bin:,
# share:, etc:) to out.
dl_install_file() {
  local name dev=${!outputDev} man=${!outputMan} doc=${!outputDoc}
  name=$(basename "$1" .install)
  opam-installer --prefix="$out" --libdir="$dev/lib" --stubsdir="$dev/lib/stublibs" \
    --topdir="$dev/lib/toplevel" --mandir="$man/share/man" --docdir="$doc/share/doc" \
    --name="$name" "$1"
}
