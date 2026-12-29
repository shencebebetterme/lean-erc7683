import Intents.Order

/-!
A single canonical ABI encoder for the runtime checker and the kernel
certificates. A chunk is (byte width, big-endian value). Keeping the width
explicit preserves zero padding, selectors, addresses and leading zero bytes.
-/
namespace Intents.ABI

abbrev Chunks := List (Nat × Nat)

structure Packed where
  size : Nat
  value : Nat
  deriving DecidableEq, Repr

private def size (xs : Chunks) : Nat := (xs.map Prod.fst).sum

def pack (xs : Chunks) : Packed :=
  ⟨size xs, xs.foldl (fun n x => (n <<< (8 * x.1)) + x.2) 0⟩

/-- No field can carry into preceding bytes when forming a packed value. -/
def wellSized (xs : Chunks) : Bool :=
  xs.all fun x => decide (0 < x.1 ∧ x.2 < 2^(8 * x.1))

private def zeros (n : Nat) : String := String.ofList (List.replicate n '0')

def hex (bytes n : Nat) : String :=
  let digits := Nat.toDigits 16 n
  zeros (2 * bytes - digits.length) ++ String.ofList digits

def render (xs : Chunks) : String :=
  "0x" ++ String.join (xs.map fun x => hex x.1 x.2)

def word : Nat → String := hex 32
def address (n : Nat) : String := "0x" ++ hex 20 n
def words (values : List Nat) : String := String.join (values.map word)

private def utf8 (s : String) : Chunks :=
  s.toUTF8.data.toList.map fun b => (1, b.toNat)

private def pad (n : Nat) : Chunks := if n = 0 then [] else [(n, 0)]
private def uints (xs : List Nat) : Chunks := xs.map fun x => (32, x)

private inductive Field where
  | fixed (data : Chunks)
  | dyn (data : Chunks)

private def uint (value : Nat) : Field := .fixed [(32, value)]

private def bytes (data : Chunks) : Field :=
  let n := size data
  .dyn ((32, n) :: (data ++ pad ((32 - n % 32) % 32)))

private def tuple (fields : List Field) : Chunks := Id.run do
  let mut heads : Chunks := []
  let mut tails : Chunks := []
  for field in fields do
    match field with
    | .fixed data => heads := heads ++ data
    | .dyn data =>
      heads := heads ++ [(32, 32 * fields.length + size tails)]
      tails := tails ++ data
  return heads ++ tails

private def array (fields : List Field) : Field :=
  .dyn ((32, fields.length) :: tuple fields)

private def byteArray (entries : List Chunks) : Field := array (entries.map bytes)

/-- ERC-7930 v1, EIP-155 namespace. Chains 1 and 10 have one-byte references. -/
private def interoperable (chain account : Nat) : Field :=
  bytes [(5, 0x0001000001), (1, chain), (1, 20), (20, account)]

/-- IFormula.Constant(uint256) -/
private def constant (n : Nat) : Field := bytes [(4, 0x3227727a), (32, n)]

private def argument : Argument → Chunks
  | .fixed n => uints [64, n, 0]
  | .variableAt i => uints [i]

def selector : Nat := 0x71c793ec
def deliverSelector : String := hex 4 selector
def deliveryData (args : List Nat) : Chunks := (4, selector) :: uints args
def abortSelector : Nat := 0xa3b8915f

theorem abort_policy : render [(4, abortSelector)] = unavailable := by decide +kernel

private def call (c : Call) : Chunks :=
  let target := interoperable destination gateway
  let budget := (4, 0x65902ec2) :: tuple [interoperable destination deliveryToken, constant c.spend,
    target, interoperable destination c.receiver]
  let timing := (4, 0x86e44665) :: tuple [bytes (utf8 "block.timestamp"), constant c.lower, constant c.upper]
  let policy := (4, 0xc7b06795) :: tuple [bytes (utf8 "abort"), bytes [(4, abortSelector)]]
  (4, 0xb16202a8) :: tuple [target, .fixed [(4, selector), (28, 0)],
    byteArray (c.arguments.map argument), byteArray [budget, timing, policy]]

private def role : Role → Chunks
  | .paymentRecipient => [(4, 0x16004ac3)]

private def payment (p : Payment) : Chunks :=
  (4, 0xa62c6fc3) :: tuple [interoperable origin paymentToken, interoperable origin escrow,
    constant p.minimum, uint p.recipientVarIdx, uint p.onStepIdx, uint p.estimatedDelaySeconds]

private def assumption (a : Assumption) : Field :=
  .dyn (tuple [bytes (utf8 a.name), bytes (uints a.data)])

/-- Calldata for IResolver.resolve(bytes). The payload format is protocol-specific. -/
def requestData (o : Order) : Chunks :=
  (4, 0xe4056186) :: tuple [bytes (uints o.words)]

/-- The ABI return value is one dynamic ResolvedOrder tuple. -/
def responseData (r : ResolvedOrder) : Chunks :=
  tuple [.dyn (tuple [byteArray (r.steps.map call), byteArray (r.variables.map role),
    byteArray (r.payments.map payment), array (r.assumptions.map assumption)])]

def reviewed {α : Type} (encode : Chunks → α) (r : ResolvedOrder) : List (String × α) :=
  r.assumptions.map fun a => (a.name, encode (uints a.data))

def request (o : Order) : String := render (requestData o)
def response (r : ResolvedOrder) : String := render (responseData r)
def review (r : ResolvedOrder) : List (String × String) := reviewed render r

end Intents.ABI
