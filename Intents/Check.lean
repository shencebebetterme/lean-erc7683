import Intents.Settlement
import Intents.ABI

namespace Intents

/-- The JSON adapter checks the fixed RPC envelope and decodes the delivery
    arguments. The actual resolver request/response bytes remain in the record. -/
structure EncodedRecord (α : Type) where
  order : Order
  request : α
  response : α
  reviewed : List (String × α)
  events : List Event

abbrev Record := EncodedRecord String
abbrev Evidence := EncodedRecord ABI.Packed

inductive Verdict where
  | accepted
  | invalidOrder
  | wrongRequest
  | wrongResponse
  | missingReview
  | invalidHistory
  deriving DecidableEq, Repr

/-- Both representations use the same dynamic ABI layout and settlement rules.
The CLI compares canonical hex. Certificates compare byte counts and values. -/
def checkWith {α : Type} [DecidableEq α] (encode : ABI.Chunks → α)
    (doc : EncodedRecord α) : Verdict :=
  match resolve doc.order with
  | none => .invalidOrder
  | some r =>
    if doc.request ≠ encode (ABI.requestData doc.order) then .wrongRequest
    else if doc.response ≠ encode (ABI.responseData r) then .wrongResponse
    else if doc.reviewed ≠ ABI.reviewed encode r then .missingReview
    else if run doc.order .funded doc.events = some .closed then .accepted
    else .invalidHistory

def check (doc : Record) : Verdict := checkWith ABI.render doc

theorem checkWith_iff {α : Type} [DecidableEq α] (encode : ABI.Chunks → α)
    (doc : EncodedRecord α) :
    checkWith encode doc = .accepted ↔
      doc.order.Valid ∧ doc.request = encode (ABI.requestData doc.order) ∧
      doc.response = encode (ABI.responseData (instructions doc.order)) ∧
      doc.reviewed = ABI.reviewed encode (instructions doc.order) ∧
      History doc.order doc.events .closed := by
  by_cases valid : doc.order.Valid
  · simp [checkWith, resolve, valid, ← history_iff]
    repeat' split
    all_goals simp_all
  · simp [checkWith, resolve, valid]

/-- Acceptance binds the wire bytes and assumption acknowledgments to the
    same typed order whose complete history has been checked. -/
theorem check_iff (doc : Record) :
    check doc = .accepted ↔
      doc.order.Valid ∧ doc.request = ABI.request doc.order ∧
      doc.response = ABI.response (instructions doc.order) ∧
      doc.reviewed = ABI.review (instructions doc.order) ∧
      History doc.order doc.events .closed :=
  checkWith_iff ABI.render doc

theorem checked_accounting {doc : Record} (h : check doc = .accepted) :
    total Event.paid doc.events + total Event.returned doc.events = doc.order.cap ∧
    total Event.fills doc.events ≤ 1 ∧ total Event.payments doc.events ≤ 1 ∧
    total Event.refunds doc.events ≤ 1 := by
  have hr := history_iff.mpr ((check_iff doc).mp h).2.2.2.2
  exact ⟨settlement_balance hr, at_most_once hr⟩

theorem checked_payment {doc : Record} (h : check doc = .accepted)
    {before after : List Event} {id : Nat} {p : Transfer}
    (paid : doc.events = before ++ .pay id p :: after) :
    ∃ r a, before = [.choose r, .fill a (spend doc.order a.caller)] ∧ Recipient r ∧
      a.Allowed doc.order r ∧ PaymentOK doc.order r id p := by
  have hr := history_iff.mpr ((check_iff doc).mp h).2.2.2.2
  rw [paid] at hr
  exact payment_requires_fill hr

/-- Constructive completion given an allowed call and successful delivery.
    The record includes the required external assumption acknowledgments. -/
theorem delivery_settles {o : Order} {r : ResolvedOrder} {who : Nat} {a : Attempt}
    (resolved : resolve o = some r) (recipient : Recipient who) (call : a.Allowed o who) :
    check ⟨o, ABI.request o, ABI.response r, ABI.review r,
      [.choose who, .fill a (spend o a.caller)] ++ finish o who⟩ = .accepted := by
  obtain ⟨valid, rfl⟩ := (resolve_iff _ _).mp resolved
  exact (check_iff _).mpr ⟨valid, rfl, rfl, rfl, history_iff.mp
    (quote_payable valid (history_iff.mpr (.delivered recipient call)))⟩

end Intents
