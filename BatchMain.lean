import Intents.Batch
import Intents.Json

/-! Adapter for decoded EVM protocol logs, token logs, balance reads and the
    actual six-word destination calldata. No input strings reach the printer. -/
open Lean Intents Intents.Wire Intents.Batch

private def domain (j : Json) : Except String Domain := do
  keys j ["chainId", "escrow"]
  return ⟨← uint j "chainId", ← address j "escrow"⟩

private def site (j : Json) : Except String Site := do
  keys j ["chainId", "call", "logIndex"]
  return ⟨← uint j "chainId", ← uint j "call", ← uint j "logIndex"⟩

private def entry (j : Json) : Except String Entry := do
  keys j ["source", "order", "recipient", "opening"]
  return ⟨← domain (← j.getObjVal? "source"), ← order (← j.getObjVal? "order"),
    ← address j "recipient", ← uint j "opening"⟩

private def fill (j : Json) : Except String Action := do
  keys j ["chainId", "to", "from", "data", "timestamp", "balance", "allowance"]
  let data ← j.getObjValAs? String "data"
  unless data.startsWith "0x3c6bda31" && data.length == 394 do
    throw "expected deliver(uint256,address,uint256,address,uint256,address) calldata"
  let words ← (List.range 6).mapM fun i =>
    hexNat ((data.drop (10 + i * 64)).take 64).toString
  let source :: pool :: args := words | throw "missing source domain"
  return .fill ⟨source, pool⟩ ⟨← uint j "chainId", ← address j "to", ← address j "from", args,
    ← uint j "timestamp", ← uint j "balance", ← uint j "allowance"⟩

private def row (j : Json) : Except String Row := do
  let common := ["event", "source", "orderId", "site", "emitter", "transfer"]
  let action ← match ← j.getObjValAs? String "event" with
    | "fill" => do
      keys j ("call" :: common)
      fill (← j.getObjVal? "call")
    | "pay" => do
      keys j ("claim" :: "remaining" :: common)
      pure (Action.pay (← site (← j.getObjVal? "claim")) (← uint j "remaining"))
    | "refund" => do
      keys j ("remaining" :: common)
      pure (Action.refund (← uint j "remaining"))
    | _ => throw "unknown event"
  return ⟨⟨← domain (← j.getObjVal? "source"), ← uint j "orderId"⟩,
    ← site (← j.getObjVal? "site"), ← address j "emitter",
    ← transfer (← j.getObjVal? "transfer"), action⟩

private def parseTrace (s : String) : Except String Trace := do
  let j ← Wire.parse s
  keys j ["format", "orders", "rows"]
  unless (← j.getObjValAs? String "format") == "interleaved-v1" do throw "unknown format"
  return ⟨← (← j.getObjValAs? (List Json) "orders").mapM entry,
    ← (← j.getObjValAs? (List Json) "rows").mapM row⟩

private def keyJson (k : Key) : Json :=
  Json.mkObj [("chainId", .str (toString k.source.chain)),
    ("escrow", .str (ABI.address k.source.pool)), ("orderId", .str (toString k.id))]

private def diagnose (t : Trace) : Batch.Verdict → Json
  | .foreignDelivery i =>
    match receiptAt t i with
    | none => .null
    | some c =>
      Json.mkObj [("pay", keyJson c.pay), ("delivery", toJson (c.delivery.map keyJson)),
        ("earlierPayment", toJson c.earlierPayment),
        ("claim", Json.mkObj [("chainId", .str (toString c.claim.chain)),
          ("call", .str (toString c.claim.call)), ("logIndex", .str (toString c.claim.logIndex))])]
  | .poolCredit i =>
    match creditAt t i with
    | none => .null
    | some c => Json.mkObj [("source", keyJson c.source),
        ("chainId", .str (toString c.receiver.chain)),
        ("escrow", .str (ABI.address c.receiver.pool)), ("amount", .str (toString c.amount))]
  | .poolBalance i =>
    match balanceAt t i with
    | none => .null
    | some c => Json.mkObj [("chainId", .str (toString c.source.chain)),
        ("escrow", .str (ABI.address c.source.pool)), ("observed", .str (toString c.observed)),
        ("expected", .str (toString c.expected))]
  | _ => .null

private def reason : Batch.Verdict → String × Option Nat
  | .accepted => ("accepted", none)
  | .emptyBook => ("emptyBook", none)
  | .duplicateOrder => ("duplicateOrder", none)
  | .badFunding => ("badFunding", none)
  | .unboundRow => ("unboundRow", none)
  | .outOfOrder => ("outOfOrder", none)
  | .badHistory => ("badHistory", none)
  | .foreignDelivery i => ("foreignDelivery", some i)
  | .poolCredit i => ("poolCredit", some i)
  | .poolBalance i => ("poolBalance", some i)

private def amounts (p : PoolTotals) : Json :=
  Json.mkObj [("chainId", .str (toString p.source.chain)), ("escrow", .str (ABI.address p.source.pool)),
    ("funded", .str (toString p.caps)), ("paid", .str (toString p.paid)),
    ("refunded", .str (toString p.refunded))]

private def report (t : Trace) (v : Batch.Verdict) : Json :=
  let (msg, i) := reason v
  let c := counts t
  Json.mkObj [("accepted", toJson (v == .accepted)), ("reason", .str msg),
    ("eventIndex", toJson i), ("conflict", diagnose t v), ("individual", toJson (individually t)),
    ("orders", toJson c.orders), ("rows", toJson c.rows), ("fills", toJson c.fills),
    ("payments", toJson c.payments), ("distinctClaims", toJson c.distinctClaims),
    ("refunds", toJson c.refunds), ("pools", toJson ((pools t).map amounts))]

private def term {α} [Repr α] (x : α) : String :=
  "\n    " ++ (reprStr x).replace "\n" "\n    "

private def detailTerm {α} [Repr α] (x : α) : String :=
  "\n    " ++ String.intercalate " " (((reprStr x).splitOn "\n").map (·.trimAscii.toString))

/-- The only variable literals below are closed structures of naturals,
    inductive constructors and lists. The byte digest is supplied separately. -/
private def certificate (t : Trace) (v : Batch.Verdict) : String := Id.run do
  let mut text := "import Intents.Batch\n\nnamespace BatchReplay\n" ++
    "set_option maxRecDepth 32768\nset_option maxHeartbeats 10000000\n\n" ++
    "def sample : Intents.Batch.Trace :=" ++ term t ++ "\n\n"
  if v == .accepted then
    text := text ++ "theorem checked : Intents.Batch.judge sample = .accepted := by decide +kernel\n\n" ++
      "theorem result : Intents.Batch.Settlement sample := Intents.Batch.sound checked\n\n"
  else
    text := text ++ "theorem diagnosed : Intents.Batch.judge sample = " ++ reprStr v ++
      " := by decide +kernel\n\ntheorem rejected : Intents.Batch.judge sample ≠ .accepted := by\n" ++
      "  rw [diagnosed]\n  decide +kernel\n\n" ++
      "theorem violates : ¬Intents.Batch.Settlement sample :=\n" ++
      "  fun s => rejected (Intents.Batch.complete s)\n\n"
    match v with
    | .foreignDelivery i =>
      text := text ++ "theorem conflict : Intents.Batch.receiptAt sample " ++ toString i ++
        " =" ++ detailTerm (receiptAt t i) ++ " := by decide +kernel\n\n"
    | .poolCredit i =>
      text := text ++ "theorem conflict : Intents.Batch.creditAt sample " ++ toString i ++
        " =" ++ detailTerm (creditAt t i) ++ " := by decide +kernel\n\n"
    | .poolBalance i =>
      text := text ++ "theorem conflict : Intents.Batch.balanceAt sample " ++ toString i ++
        " =" ++ detailTerm (balanceAt t i) ++ " := by decide +kernel\n\n"
    | _ => pure ()
    if ¬(t.rows.filterMap Row.claim).Nodup then
      text := text ++ "theorem reused : ¬(sample.rows.filterMap Intents.Batch.Row.claim).Nodup := by\n" ++
        "  decide +kernel\n\n"
  return text ++ "theorem isolated : Intents.Batch.individually sample = " ++ reprStr (individually t) ++
    " := by decide +kernel\n\ntheorem measures : Intents.Batch.counts sample =" ++ term (counts t) ++
    " ∧\n    Intents.Batch.pools sample =" ++ term (pools t) ++
    " := by decide +kernel\n\nend BatchReplay\n"

private def failJson (msg : String) : IO UInt32 := do
  IO.println (Json.mkObj [("error", .str msg)]).compress
  return 2

private def emit (proof : Bool) (s : String) : IO UInt32 := do
  match parseTrace s with
  | .error msg => failJson msg
  | .ok t =>
    let v := judge t
    let result := report t v
    let out := if proof then Json.mkObj [("report", result), ("source", .str (certificate t v))]
      else result
    IO.println out.compress
    return if v == .accepted then 0 else 1

def main (args : List String) : IO UInt32 := do
  try
    match args with
    | ["--source", path] => emit true (← IO.FS.readFile path)
    | [path] => emit false (← IO.FS.readFile path)
    | [] =>
      let stdin ← IO.getStdin
      let mut code := 0
      repeat
        let s ← stdin.getLine
        if s.isEmpty then break
        code := max code (← emit false s)
      return code
    | _ => failJson "expected one interleaved JSON file"
  catch e => failJson e.toString
