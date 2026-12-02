open! Core
open Avalon_core
open Types

let user ?(name = "ALICE") ?email ?lobby () : user_data =
  { uid = "uid-ALICE"; name; email; lobby; stats = None }
;;

(* ---- the tab title ---- *)

let title = Session.document_title

let%test_unit "the title names the screen: login, lobby picker, lobby" =
  [%test_result: string option]
    (title ~settled:true ~user:None ~lobby:None)
    ~expect:(Some "Avalon (Not Logged In)");
  [%test_result: string option]
    (title ~settled:true ~user:(Some (user ())) ~lobby:None)
    ~expect:(Some "Avalon - ALICE");
  [%test_result: string option]
    (title ~settled:true ~user:(Some (user ~lobby:"ABC" ())) ~lobby:(Some "ABC"))
    ~expect:(Some "Avalon - ABC - ALICE")
;;

let%test_unit "a player without a name yet is titled by email, or not at all" =
  [%test_result: string option]
    (title
       ~settled:true
       ~user:(Some (user ~name:"" ~email:"a@example.org" ()))
       ~lobby:None)
    ~expect:(Some "Avalon - a@example.org");
  [%test_result: string option]
    (title ~settled:true ~user:(Some (user ~name:"" ())) ~lobby:None)
    ~expect:(Some "Avalon")
;;

let%test_unit "the title is left alone while loading or showing a connection problem" =
  List.iter
    [ None; Some (user ()); Some (user ~lobby:"ABC" ()) ]
    ~f:(fun user ->
      [%test_result: string option]
        (title ~settled:false ~user ~lobby:(Option.bind user ~f:(fun u -> u.lobby)))
        ~expect:None)
;;
