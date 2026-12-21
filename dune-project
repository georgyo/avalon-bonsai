(lang dune 3.21)

; The dependency set `dune pkg lock --workspace dune-workspace.pkg dune-pkg.lock` solves
; (see docs/dune-package-management.md); nix/dune-lock reads it too, for the project's
; direct dependencies (the union of every package's `depends`). After changing it,
; re-solve: `nix run .#update-dune-lock`.
;
; Three packages, one per thing the flake builds (`buildDuneProject` in
; nix/dune-lock/project.nix runs `dune build -p <package>` and `dune install` for each):
; the site, the scene harness and the native hello world. Each installs what its
; `(install …)` or `public_name` stanzas name; see bin/dune, harness/dune and
; helloworld/dune. All the dependencies are declared on avalon-bonsai: the other two
; use a subset of them, and the lock is solved for the union anyway.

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

; The offline scene harness (harness/), a test tool: never deployed.

(package
 (name avalon-bonsai-harness))

; A native executable on Core (helloworld/), installed as bin/helloworld.

(package
 (name helloworld))
