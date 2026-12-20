(lang dune 3.21)

; The dependency set `dune pkg lock` resolves (dune-workspace enables dune package
; management). The pins and the library list mirror `query` in flake.nix: keep them in
; sync.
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
