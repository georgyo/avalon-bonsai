open! Core
open Avalon_core

let lines l = String.concat ~sep:"\n" l

let%test_unit "join_with_and covers 0..4 elements" =
  let j = Util.join_with_and in
  [%test_result: string]
    (lines
       [ j []; j [ "A" ]; j [ "A"; "B" ]; j [ "A"; "B"; "C" ]; j [ "A"; "B"; "C"; "D" ] ])
    ~expect:(lines [ ""; "A"; "A and B"; "A, B and C"; "A, B, C and D" ])
;;

let%test_unit "difference keeps order and drops present elements" =
  [%test_result: string list]
    (Util.difference [ "A"; "B"; "C"; "D" ] [ "B"; "D" ])
    ~expect:[ "A"; "C" ];
  [%test_result: string list] (Util.difference [ "A"; "B" ] []) ~expect:[ "A"; "B" ];
  [%test_result: string list] (Util.difference [] [ "A" ]) ~expect:[]
;;

(* The Firestore-string -> variant boundary: known tokens map through, everything else
   falls to the permissive default (Pending / M_pending / Canceled / Init). The phase has
   no default: the four server tokens (server/types.ts) each pick an action pane, and any
   other string, including the empty phase before a game starts, is kept in
   [Unknown_phase]. *)
let%test_unit "string parsers map known and unknown tokens" =
  let show f tokens conv = List.map tokens ~f:(fun s -> Sexp.to_string (conv (f s))) in
  let actual =
    lines
      (List.concat
         [ show Types.proposal_state_of_string [ "APPROVED"; "REJECTED"; "???" ] (fun v ->
             [%sexp (v : Types.proposal_state)])
         ; show Types.mission_state_of_string [ "SUCCESS"; "FAIL"; "???" ] (fun v ->
             [%sexp (v : Types.mission_state)])
         ; show Types.outcome_state_of_string [ "GOOD_WIN"; "EVIL_WIN"; "???" ] (fun v ->
             [%sexp (v : Types.outcome_state)])
         ; show Types.game_state_of_string [ "ACTIVE"; "ENDED"; "???" ] (fun v ->
             [%sexp (v : Types.game_state)])
         ; show
             Types.phase_of_string
             [ "TEAM_PROPOSAL"
             ; "PROPOSAL_VOTE"
             ; "MISSION_VOTE"
             ; "ASSASSINATION"
             ; ""
             ; "???"
             ]
             (fun v -> [%sexp (v : Types.phase)])
         ])
  in
  [%test_result: string]
    actual
    ~expect:
      (lines
         [ "Approved"
         ; "Rejected"
         ; "Pending"
         ; "Success"
         ; "Fail"
         ; "M_pending"
         ; "Good_win"
         ; "Evil_win"
         ; "Canceled"
         ; "Active"
         ; "Game_ended"
         ; "Init"
         ; "Team_proposal"
         ; "Proposal_vote"
         ; "Mission_vote"
         ; "Assassination"
         ; "(Unknown_phase\"\")"
         ; "(Unknown_phase ???)"
         ])
;;

let%test_unit "move_to moves a seat, and never brings back a player who has left" =
  let abcd = [ "A"; "B"; "C"; "D" ] in
  let move l name target_idx = String.concat (Util.move_to l ~name ~target_idx) in
  [%test_result: string list]
    [ move abcd "A" 2
    ; move abcd "D" 0
    ; move abcd "B" 1
    ; move abcd "A" 99
    ; move abcd "C" (-1)
    ; move [ "A"; "C"; "D" ] "B" 1
    ; move [] "A" 0
    ]
    ~expect:[ "BCAD"; "DABC"; "ABCD"; "BCDA"; "CABD"; "ACD"; "" ]
;;

let%test_unit "move_adjacent swaps a seat with its neighbour, by name" =
  let abcd = [ "A"; "B"; "C"; "D" ] in
  let move l name dir = String.concat (Util.move_adjacent l ~name ~dir) in
  [%test_result: string list]
    [ move abcd "B" `Up
    ; move abcd "B" `Down
    ; move abcd "A" `Up
    ; move abcd "D" `Down
    ; move abcd "X" `Down
    ; move (Util.move_adjacent abcd ~name:"B" ~dir:`Down) "B" `Down
    ; move [ "A" ] "A" `Down
    ; move [] "A" `Up
    ]
    ~expect:[ "BACD"; "ACBD"; "ABCD"; "ABCD"; "ABCD"; "ACDB"; "A"; "" ]
;;
