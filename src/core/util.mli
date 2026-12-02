(** Small string-list helpers ported from the original client. *)

(** [[] -> ""], [[a] -> "a"], [[a;b] -> "a and b"], [[a;b;c] -> "a, b and c"]. *)
val join_with_and : string list -> string

(** Elements of the first list not present in the second, preserving order. *)
val difference : string list -> string list -> string list

(** [move_to l ~name ~target_idx] moves [name] to index [target_idx] of [l] (clamped to
    the list), the others keeping their order: a seat dragged onto another. [l] is
    returned unchanged when [name] is not in it, so that a drag of a player who has left
    in the meantime cannot bring them back. *)
val move_to : string list -> name:string -> target_idx:int -> string list

(** [move_adjacent l ~name ~dir] swaps [name] with its neighbour in [l]: [`Up] towards the
    head, [`Down] towards the tail. [l] is returned unchanged when [name] is not in it, or
    already at that end. *)
val move_adjacent : string list -> name:string -> dir:[ `Up | `Down ] -> string list
