import Intents.Order

/-!
Canonical EVM encoding for this fixed profile. Internally, an even-length
lowercase hex string represents bytes without a 0x prefix. Each tuple element
here is either a single static word or a dynamically sized value.
-/
namespace Intents.ABI

private def zeros (n : Nat) : String := String.ofList (List.replicate n '0')

def hex (bytes n : Nat) : String :=
  let digits := Nat.toDigits 16 n
  zeros (2 * bytes - digits.length) ++ String.ofList digits

def word : Nat → String := hex 32
def address (n : Nat) : String := "0x" ++ hex 20 n
def words (values : List Nat) : String := String.join (values.map word)

private def utf8 (s : String) : String :=
  String.join (s.toUTF8.data.toList.map fun b => hex 1 b.toNat)

private inductive Field where
  | fixed (data : String)
  | dyn (data : String)

private def uint (value : Nat) : Field := .fixed (word value)

private def bytes (data : String) : Field :=
  .dyn (word (data.length / 2) ++ data ++ zeros ((64 - data.length % 64) % 64))

private def tuple (fields : List Field) : String := Id.run do
  let mut heads := ""
  let mut tails := ""
  for field in fields do
    match field with
    | .fixed data => heads := heads ++ data
    | .dyn data =>
      heads := heads ++ word (32 * fields.length + tails.length / 2)
      tails := tails ++ data
  return heads ++ tails

private def array (fields : List Field) : Field :=
  .dyn (word fields.length ++ tuple fields)

private def byteArray (entries : List String) : Field := array (entries.map bytes)

/-- ERC-7930 v1, EIP-155 namespace. Chains 1 and 10 have one-byte references. -/
private def interoperable (chain account : Nat) : Field :=
  bytes ("0001000001" ++ hex 1 chain ++ "14" ++ hex 20 account)

/-- IFormula.Constant(uint256) -/
private def constant (n : Nat) : Field := bytes ("3227727a" ++ word n)

/-- A static constant is abi.encode("", n). A variable reference is just its index. -/
private def argument : Argument → String
  | .fixed n => words [64, n, 0]
  | .variableAt i => word i

def deliverSelector : String := "71c793ec"

private def call (c : Call) : String :=
  let target := interoperable destination gateway
  let budget := "65902ec2" ++ tuple [interoperable destination deliveryToken, constant c.spend,
    target, interoperable destination c.receiver]
  let timing := "86e44665" ++ tuple [bytes (utf8 "block.timestamp"), constant c.lower, constant c.upper]
  let policy := "c7b06795" ++ tuple [bytes (utf8 "abort"), bytes (unavailable.drop 2).toString]
  "b16202a8" ++ tuple [target, .fixed (deliverSelector ++ zeros 56),
    byteArray (c.arguments.map argument), byteArray [budget, timing, policy]]

private def role : Role → String
  | .paymentRecipient => "16004ac3"

private def payment (p : Payment) : String :=
  "a62c6fc3" ++ tuple [interoperable origin paymentToken, interoperable origin escrow,
    constant p.minimum, uint p.recipientVarIdx, uint p.onStepIdx, uint p.estimatedDelaySeconds]

private def assumption (a : Assumption) : Field :=
  .dyn (tuple [bytes (utf8 a.name), bytes (words a.data)])

/-- Calldata for IResolver.resolve(bytes). The payload format is protocol-specific. -/
def request (o : Order) : String :=
  "0xe4056186" ++ tuple [bytes (words o.words)]

/-- The ABI return value is one dynamic ResolvedOrder tuple. -/
def response (r : ResolvedOrder) : String :=
  "0x" ++ tuple [.dyn (tuple [byteArray (r.steps.map call), byteArray (r.variables.map role),
    byteArray (r.payments.map payment), array (r.assumptions.map assumption)])]

def review (r : ResolvedOrder) : List (String × String) :=
  r.assumptions.map fun a => (a.name, "0x" ++ words a.data)

end Intents.ABI
