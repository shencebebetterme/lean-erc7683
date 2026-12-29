import Intents.Check

/-!
Per-prefix escrow and delivery accounting. Calculations on the destination
token are deliberately separate from the release of origin collateral.
-/
namespace Intents

def Event.delivered : Event → Nat
  | .fill _ transfer => transfer.amount
  | _ => 0

def Event.calldata : Event → Option ABI.Packed
  | .fill call _ | .abort call _ => some (ABI.pack (ABI.deliveryData call.arguments))
  | _ => none

theorem delivery_units {o : Order} {s : Phase} {es : List Event}
    (h : run o .funded es = some s) :
    total Event.delivered es = total Event.fills es * o.units := by
  replace h := history_iff.mp h
  induction h with
  | refunded _ _ ih =>
    simp [total, Event.delivered, Event.fills] at ih ⊢
    exact ih
  | _ => simp [total, Event.delivered, Event.fills, spend]

def PrefixAccounting (o : Order) (es : List Event) : Prop :=
  ∀ before after, es = before ++ after →
    ∃ q, run o .funded before = some q ∧
      q.locked o + total Event.paid before + total Event.returned before = o.cap ∧
      total Event.delivered before = total Event.fills before * o.units ∧
      total Event.fills before ≤ 1 ∧ total Event.payments before ≤ 1 ∧ total Event.refunds before ≤ 1

theorem checked_prefixes {α : Type} [DecidableEq α] {encode : ABI.Chunks → α}
    {doc : EncodedRecord α} (accepted : checkWith encode doc = .accepted) :
    PrefixAccounting doc.order doc.events := by
  intro before after split
  have done := history_iff.mpr ((checkWith_iff encode doc).mp accepted).2.2.2.2
  rw [split] at done
  obtain ⟨q, hs, _⟩ := run_append.mp done
  exact ⟨q, hs, conservation hs, delivery_units hs, at_most_once hs⟩

/-- Even a balanced pair of payment and refund amounts is insufficient.
The payout must name the recipient passed to the observed delivery call. -/
theorem checked_recipient {α : Type} [DecidableEq α] {encode : ABI.Chunks → α}
    {doc : EncodedRecord α} (accepted : checkWith encode doc = .accepted)
    {before after : List Event} {id : Nat} {p : Transfer}
    (paid : doc.events = before ++ .pay id p :: after) :
    ∃ a, before = [.choose p.recipient, .fill a (spend doc.order a.caller)] ∧
      a.arguments = delivery doc.order p.recipient ∧
      p = release p.recipient p.amount ∧ doc.order.minimum ≤ p.amount ∧ p.amount ≤ doc.order.cap := by
  have done := history_iff.mpr ((checkWith_iff encode doc).mp accepted).2.2.2.2
  rw [paid] at done
  obtain ⟨r, a, hb, _, ha, _, hp, lo, hi⟩ := payment_requires_fill done
  have eq : p.recipient = r := congrArg Transfer.recipient hp
  rw [eq]
  exact ⟨a, hb, ha.2.2.2.2.1, hp, lo, hi⟩

structure Position where
  locked : Nat
  paid : Nat
  refunded : Nat
  delivered : Nat
  deriving Repr, DecidableEq

/-- Include the opening position and every post-event position, in order. -/
def positions (o : Order) (es : List Event) : List (Option Position) :=
  (List.range (es.length + 1)).map fun i =>
    let xs := es.take i
    (run o .funded xs).map fun q =>
      ⟨q.locked o, total Event.paid xs, total Event.returned xs, total Event.delivered xs⟩

end Intents
