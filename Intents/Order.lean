import Std

/-!
A fixed two-chain ERC-7683 profile. The synthetic deployment, payload schema
and funding policy below are choices of the example protocol.
-/
namespace Intents

def origin : Nat := 1
def destination : Nat := 10
def escrow : Nat := 0x1111111111111111111111111111111111111111
def paymentToken : Nat := 0x2222222222222222222222222222222222222222
def gateway : Nat := 0x3333333333333333333333333333333333333333
def deliveryToken : Nat := 0x4444444444444444444444444444444444444444
def resolver : Nat := 0x5555555555555555555555555555555555555555
def unavailable : String := "0xa3b8915f"

def Word (n : Nat) : Prop := n < 2^256
def Account (n : Nat) : Prop := 0 < n ∧ n < 2^160
def Recipient (n : Nat) : Prop := Account n ∧ n ≠ escrow

instance (n : Nat) : Decidable (Word n) := by unfold Word; infer_instance
instance (n : Nat) : Decidable (Account n) := by unfold Account; infer_instance
instance (n : Nat) : Decidable (Recipient n) := by unfold Recipient; infer_instance

/-- All amounts are atomic units. Only `minimum` and `cap` are in the same asset. -/
structure Order where
  id : Nat
  maker : Nat
  beneficiary : Nat
  units : Nat
  minimum : Nat
  cap : Nat
  fromTime : Nat
  untilTime : Nat
  deriving Repr, DecidableEq

def Order.words (o : Order) : List Nat :=
  [o.id, o.maker, o.beneficiary, o.units, o.minimum, o.cap, o.fromTime, o.untilTime]

def Order.Valid (o : Order) : Prop :=
  0 < o.id ∧ Word o.id ∧ Recipient o.maker ∧ Account o.beneficiary ∧
  o.beneficiary ≠ gateway ∧ 0 < o.units ∧ Word o.units ∧
  0 < o.minimum ∧ o.minimum ≤ o.cap ∧ Word o.cap ∧ o.fromTime ≤ o.untilTime ∧ Word o.untilTime

instance (o : Order) : Decidable o.Valid := by unfold Order.Valid; infer_instance

inductive Argument where
  | fixed (value : Nat)
  | variableAt (index : Nat)
  deriving Repr, DecidableEq

def Argument.evaluate (values : List Nat) : Argument → Option Nat
  | .fixed n => some n
  | .variableAt i => values[i]?

def Argument.dependency : Argument → Option Nat
  | .fixed _ => none
  | .variableAt i => some i

/-- The attributes are SpendsERC20, TimingBounds and RevertPolicy, in this order. -/
structure Call where
  arguments : List Argument
  spend : Nat
  receiver : Nat
  lower : Nat
  upper : Nat
  deriving Repr, DecidableEq

structure Payment where
  minimum : Nat
  recipientVarIdx : Nat
  onStepIdx : Nat
  estimatedDelaySeconds : Nat
  deriving Repr, DecidableEq

inductive Role where
  | paymentRecipient
  deriving Repr, DecidableEq

structure Assumption where
  name : String
  data : List Nat
  deriving Repr, DecidableEq

structure ResolvedOrder where
  steps : List Call
  variables : List Role
  payments : List Payment
  assumptions : List Assumption
  deriving Repr, DecidableEq

def instructions (o : Order) : ResolvedOrder :=
  { steps := [⟨[.fixed o.id, .fixed o.beneficiary, .fixed o.units, .variableAt 0],
                o.units, o.beneficiary, o.fromTime, o.untilTime⟩]
    variables := [.paymentRecipient]
    payments := [⟨o.minimum, 0, 0, 60⟩]
    assumptions := [⟨"FrozenEscrowV1", o.words⟩,
                    ⟨"DestinationFinalityV1", [destination, gateway, deliveryToken, o.id]⟩] }

def resolve (o : Order) : Option ResolvedOrder :=
  if o.Valid then some (instructions o) else none

theorem resolve_iff (o : Order) (r : ResolvedOrder) :
    resolve o = some r ↔ o.Valid ∧ r = instructions o := by
  simp [resolve, eq_comm]

theorem funded_quote {o : Order} {r : ResolvedOrder} (h : resolve o = some r) :
    0 < o.minimum ∧ o.minimum ≤ o.cap ∧ o.cap < 2^256 ∧ o.fromTime ≤ o.untilTime := by
  have hv := ((resolve_iff o r).mp h).1
  unfold Order.Valid Word at hv
  omega

/-- This profile has a single hard edge, from the recipient choice to Call 0.
    The two index references in payment 0 point to that role and that call. -/
theorem dependencies {o : Order} {r : ResolvedOrder} (h : resolve o = some r) :
    r.variables = [.paymentRecipient] ∧
    r.steps.map (fun c => c.arguments.filterMap Argument.dependency) = [[0]] ∧
    r.payments.map (fun p => (p.recipientVarIdx, p.onStepIdx)) = [(0, 0)] := by
  rw [((resolve_iff o r).mp h).2]
  exact ⟨rfl, rfl, rfl⟩

/-- ABI decoding of the call exposes four static words to the typed checker. -/
def delivery (o : Order) (recipient : Nat) : List Nat :=
  [o.id, o.beneficiary, o.units, recipient]

theorem instantiate {o : Order} {r : ResolvedOrder} (h : resolve o = some r) (recipient : Nat) :
    r.steps.map (fun c => c.arguments.mapM (Argument.evaluate [recipient])) =
      [some (delivery o recipient)] ∧
    r.payments.map (fun p => ([recipient] : List Nat)[p.recipientVarIdx]?) =
      [some recipient] := by
  rw [((resolve_iff o r).mp h).2]
  exact ⟨rfl, rfl⟩

end Intents
