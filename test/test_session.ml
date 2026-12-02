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

(* ---- connection problems ---- *)

module Problem = Session.Problem

let waiting scope : Problem.t = { scope; message = "waiting"; provisional = true }
let dead scope : Problem.t = { scope; message = "dead"; provisional = false }
let reported = List.fold ~init:Problem.none ~f:Problem.report

(* the scope and message of the problem on screen *)
let shown set =
  Option.map (Problem.showing set) ~f:(fun p ->
    sprintf !"%{sexp:Problem.scope}: %s" p.scope p.message)
;;

let%test_unit "a watchdog's problem is over when the listener delivers" =
  let set = reported [ waiting Lobby ] in
  [%test_result: string option] (shown set) ~expect:(Some "Lobby: waiting");
  [%test_result: string option] (shown (Problem.heal set Lobby)) ~expect:None
;;

let%test_unit "a dead listener's problem survives a late delivery and a late watchdog" =
  let set = reported [ dead Lobby ] in
  [%test_result: string option]
    (shown (Problem.heal set Lobby))
    ~expect:(Some "Lobby: dead");
  (* reported after: the watchdog must not relabel it as something that heals *)
  [%test_result: string option]
    (shown (Problem.heal (Problem.report set (waiting Lobby)) Lobby))
    ~expect:(Some "Lobby: dead");
  (* reported before: the listener dying takes over from the watchdog *)
  [%test_result: string option]
    (shown (Problem.heal (reported [ waiting Lobby; dead Lobby ]) Lobby))
    ~expect:(Some "Lobby: dead")
;;

let%test_unit "tearing a scope down ends its problem, dead listener or not" =
  List.iter
    [ waiting Lobby; dead Lobby ]
    ~f:(fun problem ->
      [%test_result: string option]
        (shown (Problem.clear (reported [ problem ]) Lobby))
        ~expect:None)
;;

let%test_unit "scopes stand independently, and the widest is the one shown" =
  let set = reported [ dead Lobby; waiting Profile ] in
  [%test_result: string option] (shown set) ~expect:(Some "Profile: waiting");
  (* the profile recovering must not hide that the lobby listener is dead *)
  [%test_result: string option]
    (shown (Problem.heal set Profile))
    ~expect:(Some "Lobby: dead");
  (* leaving the lobby does not revive the profile listener *)
  [%test_result: string option]
    (shown (Problem.clear (reported [ dead Profile; dead Lobby ]) Lobby))
    ~expect:(Some "Profile: dead");
  (* nothing the session does ends a failure to start Firebase *)
  let app = reported [ dead Lobby; dead App; waiting Profile ] in
  [%test_result: string option]
    (shown (Problem.clear (Problem.clear app Lobby) Profile))
    ~expect:(Some "App: dead")
;;

(* ---- following the user document's lobby pointer ---- *)

let follow ?leaving ~pointer ~subscribed () =
  Session.follow_pointer ~pointer ~subscribed ~leaving
;;

let%test_unit "the subscription follows the pointer" =
  [%test_result: Session.pointer_move]
    (follow ~pointer:None ~subscribed:None ())
    ~expect:Stay;
  [%test_result: Session.pointer_move]
    (follow ~pointer:(Some "ABC") ~subscribed:None ())
    ~expect:(Subscribe "ABC");
  [%test_result: Session.pointer_move]
    (follow ~pointer:(Some "ABC") ~subscribed:(Some "ABC") ())
    ~expect:Stay;
  [%test_result: Session.pointer_move]
    (follow ~pointer:(Some "XYZ") ~subscribed:(Some "ABC") ())
    ~expect:(Moved "XYZ")
;;

let%test_unit "being dropped from a lobby is news unless the player asked to leave it" =
  [%test_result: Session.pointer_move]
    (follow ~pointer:None ~subscribed:(Some "ABC") ())
    ~expect:(Dropped { lobby = "ABC"; by_request = false });
  [%test_result: Session.pointer_move]
    (follow ~pointer:None ~subscribed:(Some "ABC") ~leaving:"ABC" ())
    ~expect:(Dropped { lobby = "ABC"; by_request = true });
  (* a leave still in flight for some other lobby explains nothing *)
  [%test_result: Session.pointer_move]
    (follow ~pointer:None ~subscribed:(Some "ABC") ~leaving:"XYZ" ())
    ~expect:(Dropped { lobby = "ABC"; by_request = false })
;;

let%test_unit "a leave in flight does not stop the subscription from following" =
  [%test_result: Session.pointer_move]
    (follow ~pointer:(Some "ABC") ~subscribed:None ~leaving:"ABC" ())
    ~expect:(Subscribe "ABC");
  [%test_result: Session.pointer_move]
    (follow ~pointer:(Some "XYZ") ~subscribed:(Some "ABC") ~leaving:"ABC" ())
    ~expect:(Moved "XYZ")
;;
