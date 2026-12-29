import Intents.Order

/-!
The resolver supplies a description, not custody. This module models a
particular protocol whose escrow is frozen before resolution. A trace is
scoped to one order and one finalized history of that escrow.
-/
namespace Intents

structure Transfer where
  chain : Nat
  token : Nat
  sender : Nat
  recipient : Nat
  amount : Nat
  deriving Repr, DecidableEq

def release (who amount : Nat) : Transfer :=
  ⟨origin, paymentToken, escrow, who, amount⟩

def spend (o : Order) (solver : Nat) : Transfer :=
  ⟨destination, deliveryToken, solver, o.beneficiary, o.units⟩

structure Attempt where
  chain : Nat
  target : Nat
  caller : Nat
  arguments : List Nat
  timestamp : Nat
  balance : Nat
  allowance : Nat
  deriving Repr, DecidableEq

def Attempt.Allowed (a : Attempt) (o : Order) (who : Nat) : Prop :=
  a.chain = destination ∧ a.target = gateway ∧ Account a.caller ∧ a.caller ≠ o.beneficiary ∧
  a.arguments = delivery o who ∧ o.fromTime ≤ a.timestamp ∧ a.timestamp ≤ o.untilTime ∧
  o.units ≤ a.balance ∧ o.units ≤ a.allowance ∧ Word a.balance ∧ Word a.allowance

instance (a : Attempt) (o : Order) (who : Nat) : Decidable (a.Allowed o who) := by
  unfold Attempt.Allowed
  infer_instance

/-- Only a successful transfer is a fill. The abort event records a revert
    with no transfer. Expiry carries a final non-fulfillment attestation. -/
inductive Event where
  | choose (recipient : Nat)
  | fill (call : Attempt) (transfer : Transfer)
  | abort (call : Attempt) (revertData : String)
  | expire (orderId timestamp : Nat) (noFill : Bool)
  | pay (orderId : Nat) (transfer : Transfer)
  | refund (orderId : Nat) (transfer : Transfer)
  deriving Repr, DecidableEq

inductive Outcome where
  | fulfilled
  | aborted
  | expired
  deriving DecidableEq, Repr

def outcome : List Event → Option Outcome
  | .fill .. :: _ => some .fulfilled
  | .abort .. :: _ => some .aborted
  | .expire .. :: _ => some .expired
  | _ :: es => outcome es
  | [] => none

inductive Phase where
  | funded
  | chosen (recipient : Nat)
  | due (recipient : Nat)
  | refundable (balance : Nat)
  | closed
  deriving Repr, DecidableEq

def Expired (o : Order) (id time : Nat) (clear : Bool) : Prop :=
  id = o.id ∧ clear = true ∧ o.untilTime < time ∧ Word time

instance (o : Order) (id time : Nat) (clear : Bool) : Decidable (Expired o id time clear) := by
  unfold Expired
  infer_instance

/-- A payout can exceed the quoted minimum, up to the funded cap. -/
def PaymentOK (o : Order) (who id : Nat) (t : Transfer) : Prop :=
  id = o.id ∧ t = release who t.amount ∧ o.minimum ≤ t.amount ∧ t.amount ≤ o.cap

instance (o : Order) (who id : Nat) (t : Transfer) : Decidable (PaymentOK o who id t) := by
  unfold PaymentOK
  infer_instance

def afterPayment (o : Order) (amount : Nat) : Phase :=
  if amount = o.cap then .closed else .refundable (o.cap - amount)

def step (o : Order) : Phase → Event → Option Phase
  | .funded, .choose r => if Recipient r then some (.chosen r) else none
  | .chosen r, .fill a t =>
    if a.Allowed o r ∧ t = spend o a.caller then some (.due r) else none
  | .chosen r, .abort a bytes =>
    if a.Allowed o r ∧ bytes.startsWith unavailable then some (.refundable o.cap) else none
  | .funded, .expire id time clear | .chosen _, .expire id time clear =>
    if Expired o id time clear then some (.refundable o.cap) else none
  | .due r, .pay id t =>
    if PaymentOK o r id t then some (afterPayment o t.amount) else none
  | .refundable n, .refund id t =>
    if id = o.id ∧ t = release o.maker n ∧ 0 < n then some .closed else none
  | _, _ => none

def run (o : Order) (s : Phase) : List Event → Option Phase
  | [] => some s
  | e :: rest => (step o s e).bind (fun s' => run o s' rest)

def Phase.locked (o : Order) : Phase → Nat
  | .closed => 0
  | .refundable amount => amount
  | _ => o.cap

def Event.paid : Event → Nat
  | .pay _ t => t.amount
  | _ => 0

def Event.returned : Event → Nat
  | .refund _ t => t.amount
  | _ => 0

def total (f : Event → Nat) (xs : List Event) : Nat := (xs.map f).sum

/-- The destination transfer is a different asset. Only source disbursements
    affect the source escrow. -/
theorem step_balance {o : Order} {s s' : Phase} {e : Event}
    (h : step o s e = some s') :
    s'.locked o + e.paid + e.returned = s.locked o := by
  cases s <;> cases e <;> simp [step] at h
  all_goals obtain ⟨ha, rfl⟩ := h
  all_goals try rfl
  · unfold PaymentOK at ha
    unfold afterPayment
    split <;> simp [Phase.locked, Event.paid, Event.returned] <;> omega
  · obtain ⟨_, rfl, _⟩ := ha
    simp [Phase.locked, Event.paid, Event.returned, release]

theorem run_cons {o : Order} {s t : Phase} {e : Event} {es : List Event} :
    run o s (e :: es) = some t ↔ ∃ q, step o s e = some q ∧ run o q es = some t := by
  simp [run, Option.bind_eq_some_iff]

theorem run_append {o : Order} {s t : Phase} {xs ys : List Event} :
    run o s (xs ++ ys) = some t ↔ ∃ q, run o s xs = some q ∧ run o q ys = some t := by
  induction xs generalizing s with
  | nil => simp [run]
  | cons e xs ih =>
    simp only [List.cons_append, run_cons, ih]
    constructor
    · rintro ⟨q, h, w, a, b⟩
      exact ⟨w, ⟨q, h, a⟩, b⟩
    · rintro ⟨w, ⟨q, h, a⟩, b⟩
      exact ⟨q, h, w, a, b⟩

/-- Exact conservation on every accepted prefix, including an outstanding debt. -/
theorem conservation {o : Order} {s t : Phase} {es : List Event}
    (h : run o s es = some t) :
    t.locked o + total Event.paid es + total Event.returned es = s.locked o := by
  induction es generalizing s with
  | nil => simp [run] at h; simp [h, total]
  | cons e es ih =>
    obtain ⟨q, hs, hr⟩ := run_cons.mp h
    have h1 := step_balance hs
    have h2 := ih hr
    simp [total] at h2 ⊢
    omega

theorem settlement_balance {o : Order} {es : List Event} (h : run o .funded es = some .closed) :
    total Event.paid es + total Event.returned es = o.cap := by
  simpa [Phase.locked] using conservation h

def Event.fills : Event → Nat
  | .fill .. => 1
  | _ => 0

def Event.payments : Event → Nat
  | .pay .. => 1
  | _ => 0

def Event.refunds : Event → Nat
  | .refund .. => 1
  | _ => 0

private def Phase.mayFill : Phase → Nat
  | .funded | .chosen _ => 1
  | _ => 0

private def Phase.mayPay : Phase → Nat
  | .funded | .chosen _ | .due _ => 1
  | _ => 0

private def Phase.mayRefund : Phase → Nat
  | .closed => 0
  | _ => 1

private theorem step_counts {o : Order} {s t : Phase} {e : Event} (h : step o s e = some t) :
    t.mayFill + e.fills ≤ s.mayFill ∧ t.mayPay + e.payments ≤ s.mayPay ∧
    t.mayRefund + e.refunds ≤ s.mayRefund := by
  cases s <;> cases e <;> simp [step] at h
  all_goals obtain ⟨_, rfl⟩ := h
  all_goals try decide
  all_goals try unfold afterPayment; split
  all_goals simp [Phase.mayFill, Phase.mayPay, Phase.mayRefund,
    Event.fills, Event.payments, Event.refunds]

private theorem run_counts {o : Order} {s t : Phase} {es : List Event}
    (h : run o s es = some t) :
    t.mayFill + total Event.fills es ≤ s.mayFill ∧
    t.mayPay + total Event.payments es ≤ s.mayPay ∧
    t.mayRefund + total Event.refunds es ≤ s.mayRefund := by
  induction es generalizing s with
  | nil => simp [run] at h; simp [h, total]
  | cons e es ih =>
    obtain ⟨q, hs, hr⟩ := run_cons.mp h
    have h1 := step_counts hs
    have h2 := ih hr
    simp [total] at h2 ⊢
    omega

/-- At most one fill, solver payment and maker refund, even on partial histories. -/
theorem at_most_once {o : Order} {t : Phase} {es : List Event}
    (h : run o .funded es = some t) :
    total Event.fills es ≤ 1 ∧ total Event.payments es ≤ 1 ∧ total Event.refunds es ≤ 1 := by
  have h1 := run_counts h
  simp only [Phase.mayFill, Phase.mayPay, Phase.mayRefund] at h1
  omega

theorem abort_no_payment {o : Order} {s t : Phase} {a : Attempt} {bytes : String} {tail : List Event}
    (h : run o s (.abort a bytes :: tail) = some t) : total Event.payments tail = 0 := by
  obtain ⟨q, hs, hr⟩ := run_cons.mp h
  cases s <;> simp [step] at hs
  obtain ⟨_, rfl⟩ := hs
  have h1 := (run_counts hr).2.1
  simp only [Phase.mayPay] at h1
  omega

/-- A declarative grammar for the *entire* accepted language. In particular
    expiry and abort can lead only to a full refund. A smaller refund has a
    preceding payment and an exact destination transfer in its history. -/
inductive History (o : Order) : List Event → Phase → Prop
  | start : History o [] .funded
  | bound {r : Nat} (hr : Recipient r) : History o [.choose r] (.chosen r)
  | delivered {r : Nat} {a : Attempt} (hr : Recipient r) (ha : a.Allowed o r) :
      History o [.choose r, .fill a (spend o a.caller)] (.due r)
  | timedOut {t : Nat} (late : o.untilTime < t) (hw : Word t) :
      History o [.expire o.id t true] (.refundable o.cap)
  | skipped {r t : Nat} (hr : Recipient r) (late : o.untilTime < t) (hw : Word t) :
      History o [.choose r, .expire o.id t true] (.refundable o.cap)
  | reverted {r : Nat} {a : Attempt} {b : String} (hr : Recipient r) (ha : a.Allowed o r)
      (policy : b.startsWith unavailable) :
      History o [.choose r, .abort a b] (.refundable o.cap)
  | paidAll {r : Nat} {a : Attempt} (hr : Recipient r) (ha : a.Allowed o r)
      (funded : o.minimum ≤ o.cap) :
      History o [.choose r, .fill a (spend o a.caller), .pay o.id (release r o.cap)] .closed
  | surplus {r amount : Nat} {a : Attempt} (hr : Recipient r) (ha : a.Allowed o r)
      (lower : o.minimum ≤ amount) (upper : amount < o.cap) :
      History o [.choose r, .fill a (spend o a.caller), .pay o.id (release r amount)]
        (.refundable (o.cap - amount))
  | refunded {es : List Event} {n : Nat} (cause : History o es (.refundable n)) (hn : 0 < n) :
      History o (es ++ [.refund o.id (release o.maker n)]) .closed

private theorem extend_history {o : Order} {s t : Phase} {es : List Event} {e : Event}
    (hist : History o es s) (h : step o s e = some t) :
    History o (es ++ [e]) t := by
  cases s <;> cases e <;> simp [step] at h
  · obtain ⟨hr, rfl⟩ := h
    cases hist
    exact .bound hr
  · obtain ⟨⟨rfl, rfl, late, hw⟩, rfl⟩ := h
    cases hist
    exact .timedOut late hw
  · obtain ⟨⟨ha, rfl⟩, rfl⟩ := h
    cases hist with
    | bound hr => exact .delivered hr ha
  · obtain ⟨⟨ha, policy⟩, rfl⟩ := h
    cases hist with
    | bound hr => exact .reverted hr ha (by simpa using policy)
  · obtain ⟨⟨rfl, rfl, late, hw⟩, rfl⟩ := h
    cases hist with
    | bound hr => exact .skipped hr late hw
  · obtain ⟨⟨rfl, issued, lower, upper⟩, rfl⟩ := h
    cases hist with
    | delivered hr ha =>
      unfold afterPayment
      split
      · rename_i hall
        rw [issued, hall]
        exact .paidAll hr ha (hall ▸ lower)
      · rw [issued]
        exact .surplus hr ha lower (by omega)
  · obtain ⟨⟨rfl, rfl, hn⟩, rfl⟩ := h
    exact .refunded hist hn

private theorem run_history {o : Order} {s t : Phase} {es head : List Event}
    (hs : History o head s) (h : run o s es = some t) : History o (head ++ es) t := by
  induction es generalizing head s with
  | nil =>
    simp [run] at h
    simp [← h, hs]
  | cons e es ih =>
    obtain ⟨q, hq, ht⟩ := run_cons.mp h
    simpa using ih (extend_history hs hq) ht

theorem history_iff {o : Order} {t : Phase} {es : List Event} :
    run o .funded es = some t ↔ History o es t := by
  constructor
  · intro h; exact run_history .start h
  intro h
  induction h with
  | start => rfl
  | bound hr => simp [run, step, hr]
  | delivered hr ha => simp [run, step, hr, ha]
  | timedOut late hw => simp [run, step, Expired, late, hw]
  | skipped hr late hw => simp [run, step, hr, Expired, late, hw]
  | reverted hr ha policy => simp at policy; simp [run, step, hr, ha, policy]
  | paidAll hr ha funded =>
      simp [run, step, hr, ha, PaymentOK, release, funded, afterPayment]
  | surplus hr ha lower upper =>
      simp [run, step, hr, ha, PaymentOK, release, lower, Nat.le_of_lt upper,
        afterPayment, Nat.ne_of_lt upper]
  | refunded _ hn ih =>
      exact run_append.mpr ⟨_, ih, by simp [run, step, hn]⟩

/-- A closed execution has exactly two economic outcomes. This also proves
    the converse to payment authorization: every completed fill is paid. -/
theorem disposition {o : Order} {es : List Event} (h : History o es .closed) :
    ((outcome es = some .aborted ∨ outcome es = some .expired) ∧
      total Event.fills es = 0 ∧ total Event.payments es = 0 ∧
      total Event.paid es = 0 ∧ total Event.returned es = o.cap) ∨
    (outcome es = some .fulfilled ∧ total Event.fills es = 1 ∧ total Event.payments es = 1 ∧
      o.minimum ≤ total Event.paid es ∧ total Event.paid es ≤ o.cap ∧
      total Event.returned es = o.cap - total Event.paid es) := by
  cases h with
  | paidAll hr ha funded =>
    simp [outcome, total, Event.fills, Event.payments, Event.paid, Event.returned, release, funded]
  | refunded cause _ =>
    cases cause <;> simp [outcome, total, Event.fills, Event.payments, Event.paid, Event.returned, release]
    omega

theorem payment_requires_fill {o : Order} {t : Phase} {id : Nat} {p : Transfer}
    {before after : List Event}
    (h : run o .funded (before ++ .pay id p :: after) = some t) :
    ∃ r a, before = [.choose r, .fill a (spend o a.caller)] ∧ Recipient r ∧
      a.Allowed o r ∧ PaymentOK o r id p := by
  obtain ⟨s, hs, hr⟩ := run_append.mp h
  obtain ⟨q, hq, _⟩ := run_cons.mp hr
  cases s <;> simp [step] at hq
  cases history_iff.mp hs with
  | delivered hr ha => exact ⟨_, _, rfl, hr, ha, hq.1⟩

theorem refund_requires_cause {o : Order} {t : Phase} {id : Nat} {p : Transfer}
    {before after : List Event}
    (h : run o .funded (before ++ .refund id p :: after) = some t) :
    History o before (.refundable p.amount) ∧ id = o.id ∧
    p = release o.maker p.amount ∧ 0 < p.amount ∧ after = [] := by
  obtain ⟨s, hs, hr⟩ := run_append.mp h
  obtain ⟨q, hq, ht⟩ := run_cons.mp hr
  cases s <;> simp [step] at hq
  obtain ⟨⟨rfl, rfl, hn⟩, rfl⟩ := hq
  refine ⟨history_iff.mp hs, rfl, rfl, hn, ?_⟩
  cases after <;> simp [run, step] at ht ⊢

def finish (o : Order) (r : Nat) : List Event :=
  .pay o.id (release r o.minimum) ::
    if o.minimum = o.cap then [] else [.refund o.id (release o.maker (o.cap - o.minimum))]

/-- A due solver always has a completion at the quote, even when the escrow
    exceeds the quote. This constructs events, without asserting chain liveness. -/
theorem quote_payable {o : Order} {r : Nat} {es : List Event}
    (valid : o.Valid) (h : run o .funded es = some (.due r)) :
    run o .funded (es ++ finish o r) = some .closed := by
  have le : o.minimum ≤ o.cap := by unfold Order.Valid at valid; omega
  refine run_append.mpr ⟨_, h, ?_⟩
  by_cases he : o.minimum = o.cap
  · simp [finish, run, step, PaymentOK, afterPayment, release, he]
  · have pos : 0 < o.cap - o.minimum := by omega
    simp [finish, run, step, PaymentOK, afterPayment, release, he, le, pos]

end Intents
