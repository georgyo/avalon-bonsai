(lang dune 3.21)

; Dependencies for dune package management (dune-workspace.oxcaml-pkg). Kept in step with
; flake.nix's opam query; the opam switch and the Nix build do not read this.

(package
 (name avalon-bonsai)
 (allow_empty)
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
