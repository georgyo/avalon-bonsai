(lang dune 3.21)

; The dependency set `dune pkg lock --workspace dune-workspace.pkg dune-pkg.lock` solves
; (see docs/dune-package-management.md); nix/dune-lock reads it too, for the project's
; direct dependencies. The pins and the library list mirror `query` in flake.nix: keep
; them in sync.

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
