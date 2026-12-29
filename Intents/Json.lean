import Intents.Check
import Lean.Data.Json

/-! A small, bounded JSON format for offline records. Integers other than
    the fixed RPC id use canonical decimal strings to preserve all 256 bits. -/
namespace Intents.Wire
open Lean

section
open Std.Internal.Parsec Std.Internal.Parsec.String

private def quoted : Parser String := do
  skipString "\""
  Json.Parser.str

/-- Reject duplicate object fields before a map can silently overwrite them.
    The only numeric literal used by the input schema is JSON-RPC id 1. -/
private def value : Nat → Parser Json
  | 0 => fail "nesting limit"
  | depth+1 => do
    ws
    match ← peek! with
    | '{' =>
      skip
      ws
      let mut obj : Std.TreeMap.Raw String Json := ∅
      if (← peek!) == '}' then skip; return .obj obj
      for _ in [:16] do
        ws
        let key ← quoted
        if obj.contains key then fail "duplicate object key"
        ws
        skipString ":"
        obj := obj.insert key (← value depth)
        ws
        match ← any with
        | '}' => return .obj obj
        | ',' => pure ()
        | _ => fail "object delimiter"
      fail "too many fields"
    | '[' =>
      skip
      ws
      let mut arr := #[]
      if (← peek!) == ']' then skip; return .arr arr
      for _ in [:16] do
        arr := arr.push (← value depth)
        ws
        match ← any with
        | ']' => return .arr arr
        | ',' => pure ()
        | _ => fail "array delimiter"
      fail "array too long"
    | '"' => return .str (← quoted)
    | 't' => skipString "true"; return .bool true
    | 'f' => skipString "false"; return .bool false
    | '1' => skip; return toJson (1 : Nat)
    | _ => fail "expected object, array, string, boolean or RPC id 1"

def parse (s : String) : Except String Json := do
  if s.utf8ByteSize > 65536 then throw "record exceeds 64 KiB"
  Parser.run (do let x ← value 12; ws; eof; return x) s

end

private def keys (j : Json) (names : List String) : Except String Unit := do
  let obj ← j.getObj?
  unless obj.size == names.length && names.all obj.contains do
    throw ("expected exactly " ++ String.intercalate ", " names)

private def uint (j : Json) (name : String) : Except String Nat := do
  let s ← j.getObjValAs? String name
  unless s.length ≤ 78 do throw s!"oversized {name}"
  let some n := s.toNat? | throw s!"expected decimal {name}"
  unless toString n = s ∧ Word n do throw s!"invalid uint256 {name}"
  return n

private def hexNat (digits : String) : Except String Nat := do
  let mut n := 0
  for c in digits.toList do
    if '0' ≤ c ∧ c ≤ '9' then n := n * 16 + (c.toNat - '0'.toNat)
    else if 'a' ≤ c ∧ c ≤ 'f' then n := n * 16 + (c.toNat - 'a'.toNat + 10)
    else throw "expected lowercase hex"
  return n

private def address (j : Json) (name : String) : Except String Nat := do
  let s ← j.getObjValAs? String name
  unless s.startsWith "0x" && s.length == 42 do throw s!"invalid address {name}"
  hexNat (s.drop 2).toString

def order (j : Json) : Except String Order := do
  keys j ["id", "maker", "beneficiary", "units", "minimum", "cap", "fromTime", "untilTime"]
  return ⟨← uint j "id", ← address j "maker", ← address j "beneficiary",
          ← uint j "units", ← uint j "minimum", ← uint j "cap",
          ← uint j "fromTime", ← uint j "untilTime"⟩

private def transfer (j : Json) : Except String Transfer := do
  keys j ["chainId", "token", "from", "to", "amount"]
  return ⟨← uint j "chainId", ← address j "token", ← address j "from",
          ← address j "to", ← uint j "amount"⟩

private def attempt (j : Json) : Except String Attempt := do
  keys j ["chainId", "to", "from", "data", "timestamp", "balance", "allowance"]
  let data ← j.getObjValAs? String "data"
  unless data.startsWith ("0x" ++ ABI.deliverSelector) && data.length == 266 do
    throw "expected deliver(uint256,address,uint256,address) calldata"
  let args ← ([0, 1, 2, 3] : List Nat).mapM fun i =>
    hexNat ((data.drop (10 + i * 64)).take 64).toString
  return ⟨← uint j "chainId", ← address j "to", ← address j "from", args,
          ← uint j "timestamp", ← uint j "balance", ← uint j "allowance"⟩

private def event (j : Json) : Except String Event := do
  match ← j.getObjValAs? String "event" with
  | "choose" =>
    keys j ["event", "recipient"]
    return .choose (← address j "recipient")
  | "fill" =>
    keys j ["event", "call", "transfer"]
    return .fill (← attempt (← j.getObjVal? "call")) (← transfer (← j.getObjVal? "transfer"))
  | "abort" =>
    keys j ["event", "call", "revertData"]
    let s ← j.getObjValAs? String "revertData"
    unless s.startsWith "0x" && s.length % 2 == 0 &&
      (s.drop 2).toString.toList.all (fun c => c.isDigit || ('a' ≤ c && c ≤ 'f')) do
      throw "invalid revertData"
    return .abort (← attempt (← j.getObjVal? "call")) s
  | "expire" =>
    keys j ["event", "orderId", "timestamp", "noFill"]
    return .expire (← uint j "orderId") (← uint j "timestamp") (← j.getObjValAs? Bool "noFill")
  | "pay" =>
    keys j ["event", "orderId", "transfer"]
    return .pay (← uint j "orderId") (← transfer (← j.getObjVal? "transfer"))
  | "refund" =>
    keys j ["event", "orderId", "transfer"]
    return .refund (← uint j "orderId") (← transfer (← j.getObjVal? "transfer"))
  | _ => throw "unknown event"

private def reviewed (j : Json) : Except String (String × String) := do
  keys j ["name", "data"]
  return (← j.getObjValAs? String "name", ← j.getObjValAs? String "data")

def record (j : Json) : Except String Record := do
  keys j ["order", "resolverChainId", "request", "response", "checkedAssumptions", "events"]
  unless (← uint j "resolverChainId") == origin do throw "wrong resolver chain"
  let req ← j.getObjVal? "request"
  let res ← j.getObjVal? "response"
  keys req ["jsonrpc", "method", "id", "params"]
  keys res ["jsonrpc", "id", "result"]
  for rpc in [req, res] do
    unless (← rpc.getObjValAs? String "jsonrpc") == "2.0" &&
      (← rpc.getObjValAs? Nat "id") == 1 do throw "expected JSON-RPC 2.0 id 1"
  unless (← req.getObjValAs? String "method") == "eth_call" do throw "expected eth_call"
  let [tx, .str "latest"] ← req.getObjValAs? (List Json) "params" | throw "invalid params"
  keys tx ["to", "data"]
  unless (← address tx "to") == resolver do throw "wrong resolver"
  return ⟨← order (← j.getObjVal? "order"), ← tx.getObjValAs? String "data",
          ← res.getObjValAs? String "result",
          ← (← j.getObjValAs? (List Json) "checkedAssumptions").mapM reviewed,
          ← (← j.getObjValAs? (List Json) "events").mapM event⟩

def resolution (o : Order) (r : ResolvedOrder) : Json :=
  let tx := Json.mkObj [("to", .str (ABI.address resolver)), ("data", .str (ABI.request o))]
  let req := Json.mkObj [("jsonrpc", .str "2.0"), ("id", toJson (1 : Nat)),
    ("method", .str "eth_call"), ("params", .arr #[tx, .str "latest"])]
  let res := Json.mkObj [("jsonrpc", .str "2.0"), ("id", toJson (1 : Nat)),
    ("result", .str (ABI.response r))]
  let notes := (ABI.review r).map fun (name, data) =>
    Json.mkObj [("name", .str name), ("data", .str data)]
  Json.mkObj [("resolverChainId", .str (toString origin)), ("request", req),
    ("response", res), ("assumptions", toJson notes)]

end Intents.Wire
