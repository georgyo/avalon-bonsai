(lang dune 3.21)

; Three packages, one per thing flake.nix builds with nixpkgs' buildDunePackage
; (`dune build -p <name>`, then `dune install <name>`; see docs/dune-lock-nix.md):
;
;   avalon-bonsai          the site: bin/main.bc.js plus web/ (install stanzas in bin/dune
;                          and ./dune), and the unit tests in test/
;   avalon-bonsai-harness  the offline scene harness the e2e suites drive (harness/dune)
;   helloworld             a native executable on Core (helloworld/dune)
;
; avalon-bonsai's `depends` is the dependency set `dune pkg lock --workspace
; dune-workspace.pkg dune-pkg.lock` solves (see docs/dune-package-management.md);
; nix/dune-lock reads it too, for the project's direct dependencies. After changing it,
; re-solve: `nix run .#update-dune-lock`. The other two packages are built from the same
; tree against the same lock and declare nothing of their own.

(package
 (name avalon-bonsai)
 (depends
  (ocaml-variants
   (= 5.4.0+ox))
  (oxcaml
   (= latest))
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
  ppx_inline_test))

(package
 (name avalon-bonsai-harness))

(package
 (name helloworld))
