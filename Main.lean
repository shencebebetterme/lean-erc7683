import Intents

open Intents Lean

private def phase : Phase → String
  | .funded => "funded"
  | .chosen _ => "recipientChosen"
  | .due _ => "paymentDue"
  | .refundable _ => "refundDue"
  | .closed => "closed"

private def reject (reason : String) (extra : List (String × Json) := []) : UInt32 × Json :=
  (1, Json.mkObj ([("accepted", .bool false), ("reason", .str reason)] ++ extra))

private def explain (o : Order) (events : List Event) : UInt32 × Json := Id.run do
  let mut s := Phase.funded
  for e in events, i in [:events.length] do
    let some next := step o s e |
      return reject "invalidTransition" [("eventIndex", toJson i), ("phase", .str (phase s))]
    s := next
  return reject "incomplete" [("phase", .str (phase s)), ("locked", .str (toString (s.locked o)))]

private def outcomeName : Option Outcome → String
  | some .fulfilled => "fulfilled"
  | some .expired => "expired"
  | some .aborted => "aborted"
  | none => "unknown" -- excluded by disposition for every accepted record

private def inspect (doc : Record) : UInt32 × Json :=
  match check doc with
  | .accepted =>
    (0, Json.mkObj [("accepted", .bool true), ("orderId", .str (toString doc.order.id)),
      ("outcome", .str (outcomeName (outcome doc.events))),
      ("fills", toJson (total Event.fills doc.events)),
      ("paid", .str (toString (total Event.paid doc.events))),
      ("refunded", .str (toString (total Event.returned doc.events)))])
  | .invalidOrder => reject "invalidOrder"
  | .wrongRequest => reject "wrongRequest"
  | .wrongResponse => reject "wrongResponse"
  | .missingReview => reject "missingReview"
  | .invalidHistory => explain doc.order doc.events

private def handle (preview : Bool) (s : String) : Except String (UInt32 × Json) := do
  let j ← Wire.parse s
  if preview then
    let o ← Wire.order j
    let some r := resolve o | return reject "invalidOrder"
    return (0, Wire.resolution o r)
  return inspect (← Wire.record j)

private def emit (preview : Bool) (s : String) : IO UInt32 := do
  match handle preview s with
  | .ok (code, j) => IO.println j.compress; return code
  | .error msg =>
    IO.println (Json.mkObj [("error", .str msg)]).compress
    return 2

def main (args : List String) : IO UInt32 := do
  let (preview, files) := match args with
    | "--resolve" :: files => (true, files)
    | _ => (false, args)
  match files with
  | [file] =>
    try emit preview (← IO.FS.readFile file)
    catch e =>
      IO.eprintln e.toString
      return 2
  | [] =>
    let stdin ← IO.getStdin
    let mut code := 0
    repeat
      let line ← stdin.getLine
      if line.isEmpty then break
      code := max code (← emit preview line)
    return code
  | _ =>
    IO.eprintln "Usage: intents [--resolve] [file.json] (reads JSON lines from stdin by default)"
    return 2
