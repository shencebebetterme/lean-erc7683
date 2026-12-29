import Intents.Settlement

/-!
Interleaved successful fills under a prefunded escrow policy. Keys are scoped
to the source pool. A delivery locator is scoped to the destination execution.
We project to the existing single-order state machine only *after* giving the
physical transfers and their domains a separate check.
-/
namespace Intents.Batch

structure Domain where
  chain : Nat
  pool : Nat
  deriving Repr, DecidableEq

structure Key where
  source : Domain
  id : Nat
  deriving Repr, DecidableEq

/-- The local EVM harness numbers state-changing calls on each chain.
    These are receipt-local log indices, not block-wide log indices. -/
structure Site where
  chain : Nat
  call : Nat
  logIndex : Nat
  deriving Repr, DecidableEq

structure Entry where
  source : Domain
  order : Order
  recipient : Nat
  opening : Nat
  deriving Repr, DecidableEq

def Entry.key (m : Entry) : Key := ⟨m.source, m.order.id⟩

inductive Action where
  | fill (declared : Domain) (attempt : Attempt)
  | pay (receipt : Site) (remaining : Nat)
  | refund (remaining : Nat)
  deriving Repr, DecidableEq

/-- One successful call emits a Transfer (log 0) and a protocol log (log 1). -/
structure Row where
  key : Key
  site : Site
  emitter : Nat
  transfer : Transfer
  action : Action
  deriving Repr, DecidableEq

structure Trace where
  orders : List Entry
  rows : List Row
  deriving Repr, DecidableEq

def Row.claim (r : Row) : Option Site :=
  match r.action with
  | .pay site _ => some site
  | _ => none

def Row.post (r : Row) : Option Nat :=
  match r.action with
  | .pay _ n | .refund n => some n
  | _ => none

def Row.isFill (r : Row) : Bool :=
  match r.action with
  | .fill .. => true
  | _ => false

def Row.issued (r : Row) : Option Site := if r.isFill then some r.site else none

def Row.filledKey (r : Row) : Option Key := r.issued.map fun _ => r.key

def Row.paidKey (r : Row) : Option Key := r.claim.map fun _ => r.key

/-- Use the canonical source constants only inside the single-order model. -/
def localize (t : Transfer) : Transfer := {t with chain := origin, sender := escrow}

def Row.event (r : Row) : Event :=
  match r.action with
  | .fill _ a => .fill a r.transfer
  | .pay .. => .pay r.key.id (localize r.transfer)
  | .refund .. => .refund r.key.id (localize r.transfer)

def Row.stamped (r : Row) : Prop :=
  0 < r.site.call ∧ Word r.site.call ∧ r.site.logIndex = 1 ∧
  r.transfer.chain = r.site.chain ∧
  match r.action with
  | .fill declared _ =>
    r.site.chain = destination ∧ r.emitter = gateway ∧ declared = r.key.source
  | _ =>
    r.site.chain = r.key.source.chain ∧ r.emitter = r.key.source.pool ∧
    r.transfer.sender = r.key.source.pool

instance (r : Row) : Decidable r.stamped := by
  unfold Row.stamped
  cases r.action <;> infer_instance

def earlier (r s : Row) : Prop :=
  r.site.chain = s.site.chain → r.site.call < s.site.call

instance (r s : Row) : Decidable (earlier r s) := by unfold earlier; infer_instance

def project (k : Key) (rows : List Row) : List Event :=
  (rows.filter (fun r => r.key == k)).map Row.event

def history (m : Entry) (rows : List Row) : List Event :=
  .choose m.recipient :: project m.key rows

def individually (t : Trace) : Bool :=
  t.orders.all fun m => decide (m.order.Valid ∧ run m.order .funded (history m t.rows) = some .closed)

/-- A source asset is counted only in its own pool. Even the same token
    address on two different chains denotes two separate ledgers. -/
def pooled (d : Domain) (ms : List Entry) (f : Entry → Nat) : Nat :=
  (ms.map fun m => if m.source = d then f m else 0).sum

def funded (d : Domain) (ms : List Entry) : Nat := pooled d ms (·.order.cap)

def outgoing (d : Domain) (f : Event → Nat) (xs : List Row) : Nat :=
  (xs.map fun r => if r.key.source = d then f r.event else 0).sum

def locked (m : Entry) (rows : List Row) : Nat :=
  match run m.order .funded (history m rows) with
  | some q => q.locked m.order
  | none => 0

def reserved (d : Domain) (t : Trace) (rows : List Row) : Nat :=
  pooled d t.orders fun m => locked m rows

def prefunded (ms : List Entry) (m : Entry) : Prop :=
  0 < m.source.chain ∧ Word m.source.chain ∧ m.source.chain ≠ destination ∧
  Account m.source.pool ∧ m.source.pool ≠ paymentToken ∧ m.source.pool ≠ m.order.maker ∧
  m.source.pool ≠ m.recipient ∧ Word m.opening ∧ m.opening = funded m.source ms

instance (ms : List Entry) (m : Entry) : Decidable (prefunded ms m) := by
  unfold prefunded
  infer_instance

/-- Match the pay log to a concrete earlier delivery. There is no separate
    test for unique claims. Injectivity is a consequence of the rules below. -/
def linked (seen : List Row) (r : Row) : Prop :=
  match r.claim with
  | some ref => ∃ e ∈ seen, e.site = ref ∧ e.key = r.key ∧ e.isFill = true
  | none => True

instance (seen : List Row) (r : Row) : Decidable (linked seen r) := by
  unfold linked
  cases r.claim <;> infer_instance

def backed (ms : List Entry) (seen : List Row) (r : Row) : Prop :=
  match r.post with
  | none => True
  | some n =>
    let d := r.key.source
    n + outgoing d Event.paid (seen ++ [r]) + outgoing d Event.returned (seen ++ [r]) = funded d ms

instance (ms : List Entry) (seen : List Row) (r : Row) : Decidable (backed ms seen r) := by
  unfold backed
  cases r.post <;> infer_instance

/-- During settlement every admitted pool is disbursement-only. A payment
    or refund to a different pool on the same chain would change that pool's
    balance, even after its own last observation. Addresses are chain-local. -/
def Row.receiver (r : Row) : Domain := ⟨r.transfer.chain, r.transfer.recipient⟩

inductive Verdict where
  | accepted
  | emptyBook
  | duplicateOrder
  | badFunding
  | unboundRow
  | outOfOrder
  | badHistory
  | foreignDelivery (index : Nat)
  | poolCredit (index : Nat)
  | poolBalance (index : Nat)
  deriving Repr, DecidableEq

def scan (ms : List Entry) (seen : List Row) : List Row → Verdict
  | [] => .accepted
  | r :: rs =>
    if ¬linked seen r then .foreignDelivery seen.length
    else if r.receiver ∈ ms.map Entry.source then .poolCredit seen.length
    else if ¬backed ms seen r then .poolBalance seen.length
    else scan ms (seen ++ [r]) rs

def judge (t : Trace) : Verdict :=
  if t.orders.isEmpty then .emptyBook
  else if ¬(t.orders.map Entry.key).Nodup then .duplicateOrder
  else if ¬(∀ m ∈ t.orders, prefunded t.orders m) then .badFunding
  else if ¬(∀ r ∈ t.rows, r.key ∈ t.orders.map Entry.key ∧ r.stamped) then .unboundRow
  else if ¬t.rows.Pairwise earlier then .outOfOrder
  else if ¬individually t then .badHistory
  else scan t.orders [] t.rows

private theorem scanned {ms : List Entry} {r : Row} {seen before after : List Row}
    (h : scan ms seen (before ++ r :: after) = .accepted) :
    linked (seen ++ before) r ∧ r.receiver ∉ ms.map Entry.source ∧
      backed ms (seen ++ before) r := by
  induction before generalizing seen with
  | nil =>
    simp [scan, -List.mem_map] at h
    split at h <;> try contradiction
    split at h <;> try contradiction
    split at h <;> try contradiction
    simpa using And.intro (by assumption : linked seen r)
      (And.intro (by assumption : r.receiver ∉ ms.map Entry.source)
        (by assumption : backed ms seen r))
  | cons x xs ih =>
    simp [scan, -List.mem_map] at h
    split at h <;> try contradiction
    split at h <;> try contradiction
    split at h <;> try contradiction
    simpa using ih h

private structure Facts (t : Trace) : Prop where
  nonempty : t.orders ≠ []
  unique : (t.orders.map Entry.key).Nodup
  funded : ∀ m ∈ t.orders, prefunded t.orders m
  bound : ∀ r ∈ t.rows, r.key ∈ t.orders.map Entry.key ∧ r.stamped
  ordered : t.rows.Pairwise earlier
  closed : ∀ m ∈ t.orders, m.order.Valid ∧ run m.order .funded (history m t.rows) = some .closed
  step : ∀ xs r ys, t.rows = xs ++ r :: ys →
    linked xs r ∧ r.receiver ∉ t.orders.map Entry.source ∧ backed t.orders xs r

private theorem facts {t : Trace} (h : judge t = .accepted) : Facts t := by
  unfold judge at h
  split at h
  · contradiction
  repeat' first | split at h | contradiction
  rename_i ha hu hf hb ho hc
  have hi : individually t = true := by simpa using hc
  refine ⟨by simpa using ha, Decidable.of_not_not hu, Decidable.of_not_not hf,
    Decidable.of_not_not hb, Decidable.of_not_not ho, ?_, ?_⟩
  · simpa [individually] using hi
  · intro xs r ys eq
    rw [eq] at h
    exact scanned h

private theorem visit_count (k : Key) (rows : List Row) :
    (rows.filterMap Row.paidKey).count k = total Event.payments (project k rows) ∧
    (rows.filterMap Row.filledKey).count k = total Event.fills (project k rows) := by
  induction rows with
  | nil => exact ⟨rfl, rfl⟩
  | cons r rs ih =>
    cases kind : r.action <;> by_cases hk : r.key = k <;>
      simp [Row.paidKey, Row.claim, Row.filledKey, Row.issued, Row.isFill,
        project, total, kind, hk, Row.event, Event.payments, Event.fills] at ih ⊢ <;> omega

private theorem no_cancel (xs : List Row) :
    outcome (xs.map Row.event) ≠ some .aborted ∧ outcome (xs.map Row.event) ≠ some .expired := by
  induction xs with
  | nil => simp [outcome]
  | cons x xs ih =>
    cases kind : x.action <;> simp [Row.event, kind, outcome, ih]

/-- Payment keys and fill keys are each a permutation of the admitted keys.
    In particular an order cannot disappear when a numeric ID is reused. -/
theorem key_permutations {t : Trace} (h : judge t = .accepted) :
    (t.rows.filterMap Row.paidKey).Perm (t.orders.map Entry.key) ∧
    (t.rows.filterMap Row.filledKey).Perm (t.orders.map Entry.key) := by
  have f := facts h
  rw [List.perm_iff_count, List.perm_iff_count, ← forall_and]
  intro k
  rw [(visit_count k t.rows).1, (visit_count k t.rows).2, f.unique.count]
  by_cases hk : k ∈ t.orders.map Entry.key
  · rw [ite_eq_left hk]
    obtain ⟨m, hm, rfl⟩ := List.mem_map.mp hk
    have full := disposition (history_iff.mp (f.closed m hm).2)
    rcases full with ⟨err, _⟩ | ⟨_, hf, hp, _⟩
    · have nc := no_cancel (t.rows.filter (fun r => r.key == m.key))
      cases err with
      | inl ha => exact absurd ha nc.1
      | inr he => exact absurd he nc.2
    · simpa [history, total, Event.payments, Event.fills] using And.intro hp hf
  · have miss : project k t.rows = [] := by
      have absent : ∀ r ∈ t.rows, ¬r.key = k :=
        fun r hr eq => hk (eq ▸ (f.bound r hr).1)
      simpa [project] using absent
    rw [miss, ite_eq_right hk]
    exact ⟨rfl, rfl⟩

private theorem sites {t : Trace} (f : Facts t) :
    (t.rows.map Row.site).Nodup := by
  apply List.pairwise_map.mpr
  refine f.ordered.imp ?_
  intro r s before eq
  have lt := before (congrArg Site.chain eq)
  rw [eq] at lt
  exact Nat.lt_irrefl _ lt

private theorem same_site {t : Trace} (f : Facts t) {r s : Row}
    (hr : r ∈ t.rows) (hs : s ∈ t.rows) (eq : r.site = s.site) : r = s := by
  obtain ⟨i, hi, rfl⟩ := List.mem_iff_getElem.mp hr
  obtain ⟨j, hj, rfl⟩ := List.mem_iff_getElem.mp hs
  have e : i = j := (sites f).getElem_inj (hi := by simpa) (hj := by simpa) |>.mp (by simpa)
  subst j
  rfl

private theorem witness {t : Trace} (f : Facts t) {r : Row} {c : Site}
    (hr : r ∈ t.rows) (hc : r.claim = some c) :
    ∃ e ∈ t.rows, e.site = c ∧ e.key = r.key := by
  obtain ⟨xs, ys, eq⟩ := List.mem_iff_append.mp hr
  have hl := (f.step xs r ys eq).1
  rw [linked, hc] at hl
  obtain ⟨e, he, site, key, _⟩ := hl
  exact ⟨e, eq ▸ List.mem_append_left _ he, site, key⟩

/-- Even if distinct source pools register identical numeric order IDs, a
    destination receipt cannot authorize two releases anywhere in this trace. -/
theorem claims_once {t : Trace} (h : judge t = .accepted) :
    (t.rows.filterMap Row.claim).Nodup := by
  have f := facts h
  have hp := f.unique.perm (key_permutations h).1.symm
  simp only [List.nodup_iff_pairwise_ne, List.pairwise_filterMap] at hp ⊢
  refine hp.imp_of_mem ?_
  intro r s hr hs ne c hc c' hc' eq
  subst c'
  obtain ⟨e, he, ec, er⟩ := witness f hr hc
  obtain ⟨e', he', ec', es⟩ := witness f hs hc'
  have eqe := same_site f he he' (ec.trans ec'.symm)
  subst e'
  exact ne r.key (by simp [Row.paidKey, hc]) s.key (by simp [Row.paidKey, hc']) (er.symm.trans es)

private theorem pooled_congr {d : Domain} {ms : List Entry} {f g : Entry → Nat}
    (h : ∀ m ∈ ms, f m = g m) : pooled d ms f = pooled d ms g := by
  unfold pooled
  exact congrArg List.sum (List.map_congr_left fun m hm => by rw [h m hm])

private theorem pooled_add (d : Domain) (ms : List Entry) (f g : Entry → Nat) :
    pooled d ms (fun m => f m + g m) = pooled d ms f + pooled d ms g := by
  induction ms with
  | nil => rfl
  | cons m ms ih =>
    by_cases eq : m.source = d <;> simp [pooled, eq] at ih ⊢ <;> omega

private theorem pooled_zero (d : Domain) (ms : List Entry) :
    pooled d ms (fun _ => 0) = 0 := by
  induction ms <;> simp_all [pooled]

private theorem contribution (d : Domain) (ms : List Entry) (k : Key) (n : Nat)
    (hu : (ms.map Entry.key).Nodup) (hk : k ∈ ms.map Entry.key) :
    pooled d ms (fun m => if k = m.key then n else 0) = if k.source = d then n else 0 := by
  induction ms with
  | nil => contradiction
  | cons m ms ih =>
    rw [List.map_cons, List.nodup_cons] at hu
    rw [List.map_cons, List.mem_cons] at hk
    by_cases eq : k = m.key
    · subst k
      have zero : pooled d ms (fun e => if m.key = e.key then n else 0) = 0 := by
        refine (pooled_congr ?_).trans (pooled_zero d ms)
        intro e he
        exact ite_eq_right (fun h => hu.1 (List.mem_map.mpr ⟨e, he, h.symm⟩))
      change (if m.source = d then (if m.key = m.key then n else 0) else 0) +
        pooled d ms _ = _
      rw [zero, ite_eq_left rfl, Nat.add_zero]
      rfl
    · change (if m.source = d then (if k = m.key then n else 0) else 0) + pooled d ms _ = _
      simpa [eq] using ih hu.2 (hk.resolve_left eq)

/-- Partition an independent sum of recorded transfers. A row contributes to
    exactly one projection, by coverage and uniqueness of the order keys. -/
private theorem partition (ms : List Entry) (d : Domain) (f : Event → Nat) (xs : List Row)
    (hu : (ms.map Entry.key).Nodup) (covered : ∀ r ∈ xs, r.key ∈ ms.map Entry.key) :
    pooled d ms (fun m => total f (project m.key xs)) = outgoing d f xs := by
  induction xs with
  | nil => exact pooled_zero d ms
  | cons r xs ih =>
    have row := contribution d ms r.key (f r.event) hu (covered r (by simp))
    have rest := ih (fun s hs => covered s (List.mem_cons_of_mem r hs))
    have step (m : Entry) : total f (project m.key (r :: xs)) =
        (if r.key = m.key then f r.event else 0) + total f (project m.key xs) := by
      by_cases he : r.key = m.key <;> simp [total, project, he]
    simp only [step]
    rw [pooled_add, row, rest]
    rfl

private theorem history_append (m : Entry) (xs ys : List Row) :
    history m (xs ++ ys) = history m xs ++ project m.key ys := by
  simp [history, project]

theorem prefix_accounting {t : Trace} (h : judge t = .accepted) (m : Entry) (hm : m ∈ t.orders)
    (xs ys : List Row) (eq : t.rows = xs ++ ys) :
    ∃ q, run m.order .funded (history m xs) = some q ∧
      q.locked m.order + total Event.paid (project m.key xs) +
        total Event.returned (project m.key xs) = m.order.cap := by
  have done := ((facts h).closed m hm).2
  rw [eq, history_append] at done
  obtain ⟨q, hs, _⟩ := run_append.mp done
  exact ⟨q, hs, by simpa [Phase.locked, total, history, Event.paid, Event.returned] using conservation hs⟩

/-- At any cut of the actual merged stream, the phase balances of that pool
    plus both kinds of disbursement from that pool equal its initial caps. -/
theorem pooled_conservation {t : Trace} (h : judge t = .accepted) (d : Domain)
    (xs ys : List Row) (eq : t.rows = xs ++ ys) :
    reserved d t xs + outgoing d Event.paid xs + outgoing d Event.returned xs = funded d t.orders := by
  have f := facts h
  have covered (r : Row) (hr : r ∈ xs) : r.key ∈ t.orders.map Entry.key :=
    (f.bound r (eq ▸ List.mem_append_left _ hr)).1
  rw [← partition t.orders d Event.paid xs f.unique covered,
    ← partition t.orders d Event.returned xs f.unique covered]
  unfold reserved funded
  rw [← pooled_add, ← pooled_add]
  apply pooled_congr
  intro m hm
  obtain ⟨q, hs, balance⟩ := prefix_accounting h m hm xs ys eq
  simpa [locked, hs] using balance

theorem observed_reserve {t : Trace} (h : judge t = .accepted)
    (xs : List Row) (r : Row) (ys : List Row) (eq : t.rows = xs ++ r :: ys)
    (n : Nat) (obs : r.post = some n) :
    n = reserved r.key.source t (xs ++ [r]) := by
  have read := ((facts h).step xs r ys eq).2.2
  rw [backed, obs] at read
  have balance := pooled_conservation h r.key.source (xs ++ [r]) ys (by simpa)
  dsimp at read
  omega

theorem closed_pool {t : Trace} (h : judge t = .accepted) (m : Entry) (hm : m ∈ t.orders) :
    outgoing m.source Event.paid t.rows + outgoing m.source Event.returned t.rows = m.opening := by
  have f := facts h
  have zero : reserved m.source t t.rows = 0 := by
    refine (pooled_congr ?_).trans (pooled_zero m.source t.orders)
    intro e he
    simp [locked, (f.closed e he).2, Phase.locked]
  have initial := f.funded m hm
  unfold prefunded at initial
  have balance := pooled_conservation h m.source t.rows [] (by simp)
  omega

/-- No observed transfer credits a registered pool, including after its
    last release. A matching address on another chain is a different account. -/
theorem pool_isolation {t : Trace} (h : judge t = .accepted) (m : Entry) (hm : m ∈ t.orders)
    (r : Row) (hr : r ∈ t.rows) :
    r.transfer.chain = m.source.chain → r.transfer.recipient ≠ m.source.pool := by
  obtain ⟨xs, ys, eq⟩ := List.mem_iff_append.mp hr
  intro chain recipient
  apply ((facts h).step xs r ys eq).2.1
  exact List.mem_map.mpr ⟨m, hm, by simp [Row.receiver, chain, recipient]⟩

/-- Independent payment-token ledger. It reads only the physical transfers,
    with no order keys, event kinds, claims or reported remaining balances. -/
def movement (d : Domain) (party : Transfer → Nat) (xs : List Row) : Nat :=
  (xs.map fun r =>
    let u := r.transfer
    if u.token = paymentToken ∧ (⟨u.chain, party u⟩ : Domain) = d then u.amount else 0).sum

private def rightToken : Event → Prop
  | .fill _ u => u.token = deliveryToken
  | .pay _ u | .refund _ u => u.token = paymentToken
  | _ => True

private theorem token_history {o es s} (hist : History o es s) :
    ∀ e ∈ es, rightToken e := by
  induction hist <;> simp_all [rightToken, spend, release]
  case refunded ih =>
    intro e he
    rcases he with old | rfl
    · exact ih e old
    · rfl

private theorem movements {t : Trace} (h : judge t = .accepted) (m : Entry) (hm : m ∈ t.orders)
    (xs : List Row) (sub : xs ⊆ t.rows) :
    movement m.source Transfer.recipient xs = 0 ∧
    movement m.source Transfer.sender xs =
      outgoing m.source Event.paid xs + outgoing m.source Event.returned xs := by
  induction xs with
  | nil => exact ⟨rfl, rfl⟩
  | cons r rs ih =>
    have hr : r ∈ t.rows := sub (by simp)
    obtain ⟨noneIn, allOut⟩ := ih (fun _ hs => sub (List.mem_cons_of_mem r hs))
    have outside : r.receiver ≠ m.source := fun he =>
      pool_isolation h m hm r hr (congrArg Domain.chain he) (congrArg Domain.pool he)
    obtain ⟨key, stamp⟩ := (facts h).bound r hr
    obtain ⟨k, hk, eq⟩ := List.mem_map.mp key
    have token : rightToken r.event := by
      apply token_history (history_iff.mp ((facts h).closed k hk).2)
      exact List.mem_cons_of_mem _ (List.mem_map.mpr
        ⟨r, List.mem_filter.mpr ⟨hr, by simp [eq]⟩, rfl⟩)
    unfold Row.receiver at outside
    simp only [movement, outgoing, List.map_cons, List.sum_cons] at noneIn allOut ⊢
    refine ⟨by simp [outside, noneIn], ?_⟩
    rw [allOut]
    cases kind : r.action <;>
      simp only [Row.stamped, Row.event, kind, rightToken, localize] at stamp token
    · simp [Row.event, kind, token, deliveryToken, paymentToken, Event.paid, Event.returned]
    all_goals
      obtain ⟨_, _, _, chain, source, _, sender⟩ := stamp
      simp [Row.event, kind, token, chain, source, sender, localize, Event.paid,
        Event.returned, Nat.add_assoc, Nat.add_left_comm]

/-- All prefix liabilities match the opening balance plus recorded credits
    less debits. The additive equation also rules out natural-number underflow. -/
theorem token_balance {t : Trace} (h : judge t = .accepted) (m : Entry) (hm : m ∈ t.orders)
    (xs ys : List Row) (eq : t.rows = xs ++ ys) :
    movement m.source Transfer.recipient xs = 0 ∧
    reserved m.source t xs + movement m.source Transfer.sender xs =
      m.opening + movement m.source Transfer.recipient xs := by
  obtain ⟨noIn, spent⟩ := movements h m hm xs (fun _ hr => eq ▸ List.mem_append_left _ hr)
  have funding := (facts h).funded m hm
  unfold prefunded at funding
  have balance := pooled_conservation h m.source xs ys eq
  exact ⟨noIn, by omega⟩

theorem token_closed {t : Trace} (h : judge t = .accepted) (m : Entry) (hm : m ∈ t.orders) :
    movement m.source Transfer.recipient t.rows = 0 ∧
    movement m.source Transfer.sender t.rows = m.opening := by
  obtain ⟨noIn, spent⟩ := movements h m hm t.rows (List.Subset.refl _)
  exact ⟨noIn, spent.trans (closed_pool h m hm)⟩

private theorem lengths (rows : List Row) :
    (rows.filterMap Row.claim).length = (rows.filterMap Row.paidKey).length ∧
    (rows.filterMap Row.issued).length = (rows.filterMap Row.filledKey).length := by
  induction rows with
  | nil => exact ⟨rfl, rfl⟩
  | cons r rs ih =>
    cases kind : r.action <;>
      simp [Row.paidKey, Row.claim, Row.filledKey, Row.issued, Row.isFill, kind, ih]

/-- The multiset of claimed receipts is exactly the multiset of observed
    delivery sites, including when payouts occur in a different order. -/
theorem receipt_permutation {t : Trace} (h : judge t = .accepted) :
    (t.rows.filterMap Row.claim).Perm (t.rows.filterMap Row.issued) := by
  have f := facts h
  have unique := claims_once h
  have issued : (t.rows.filterMap Row.issued).Nodup := by
    have hs := sites f
    rw [List.nodup_iff_pairwise_ne, List.pairwise_map] at hs
    rw [List.nodup_iff_pairwise_ne, List.pairwise_filterMap]
    refine hs.imp ?_
    intro a b ne c hc d hd
    cases ha : a.isFill <;> simp [Row.issued, ha] at hc
    cases hb : b.isFill <;> simp [Row.issued, hb] at hd
    exact hc ▸ hd ▸ ne
  have sub : (t.rows.filterMap Row.claim) ⊆ (t.rows.filterMap Row.issued) := by
    intro c hc
    obtain ⟨r, hr, pay⟩ := List.mem_filterMap.mp hc
    obtain ⟨xs, ys, eq⟩ := List.mem_iff_append.mp hr
    have link := (f.step xs r ys eq).1
    rw [linked, pay] at link
    obtain ⟨e, he, site, _, fill⟩ := link
    exact List.mem_filterMap.mpr ⟨e, eq ▸ List.mem_append_left _ he, by simp [Row.issued, fill, site]⟩
  have same : (t.rows.filterMap Row.claim).length = (t.rows.filterMap Row.issued).length := by
    rw [(lengths t.rows).1, (lengths t.rows).2,
      (key_permutations h).1.length_eq, (key_permutations h).2.length_eq]
  apply (List.perm_ext_iff_of_nodup unique issued).mpr
  intro c
  refine ⟨fun hc => sub hc, fun hc => ?_⟩
  apply Decidable.byContradiction
  intro absent
  have more := List.nodup_cons.mpr (And.intro absent unique)
  have sub' : c :: t.rows.filterMap Row.claim ⊆ t.rows.filterMap Row.issued := by
    intro a ha
    rcases List.mem_cons.mp ha with rfl | hmem
    · exact hc
    · exact sub hmem
  have lt := more.length_le_of_subset sub'
  rw [List.length_cons] at lt
  omega

/-- The payment, admitted terms, physical delivery and original recipient
    selection agree. The witness occurs in the strict prefix of the payment. -/
def Authorized (orders : List Entry) (before : List Row) (p : Row) (ref : Site) : Prop :=
  ∃ m ∈ orders, m.key = p.key ∧
    ∃ e ∈ before, e.site = ref ∧ e.key = p.key ∧ e.emitter = gateway ∧ e.site.chain = destination ∧
      ∃ a, e.action = .fill m.source a ∧ a.Allowed m.order m.recipient ∧
        e.transfer = spend m.order a.caller ∧ p.site.chain = m.source.chain ∧
        p.emitter = m.source.pool ∧
        p.transfer = ⟨m.source.chain, paymentToken, m.source.pool, m.recipient, p.transfer.amount⟩ ∧
        m.order.minimum ≤ p.transfer.amount ∧ p.transfer.amount ≤ m.order.cap

theorem paid_delivery {t : Trace} (h : judge t = .accepted) (xs : List Row) (p : Row)
    (ys : List Row) (eq : t.rows = xs ++ p :: ys) (ref : Site) (pay : p.claim = some ref) :
    Authorized t.orders xs p ref := by
  have f := facts h
  have link := (f.step xs p ys eq).1
  rw [linked, pay] at link
  obtain ⟨e, he, site, key, isFill⟩ := link
  obtain ⟨registered, stamp⟩ := f.bound p (by rw [eq]; simp)
  obtain ⟨m, hm, mk⟩ := List.mem_map.mp registered
  have deliveryStamp := (f.bound e (eq ▸ List.mem_append_left _ he)).2
  have complete := (f.closed m hm).2
  cases hp : p.action <;> simp [Row.claim, hp] at pay
  have row : project m.key (p :: ys) =
      .pay p.key.id (localize p.transfer) :: project m.key ys := by
    simp [project, mk, Row.event, hp]
  rw [eq, history_append, row] at complete
  obtain ⟨who, a, prior, _, allowed, _, issued, lo, hi⟩ := payment_requires_fill complete
  obtain ⟨bound, prefixEq⟩ := List.cons.inj prior
  cases Event.choose.inj bound
  have observed : e.event ∈ project m.key xs :=
    List.mem_map.mpr ⟨e, List.mem_filter.mpr ⟨he, by simp [key, mk]⟩, rfl⟩
  rw [prefixEq, List.mem_singleton] at observed
  cases hevent : e.action <;> simp [Row.isFill, hevent] at isFill
  simp [Row.event, hevent] at observed
  obtain ⟨rfl, transfer⟩ := observed
  simp only [Row.stamped, hevent] at deliveryStamp
  simp only [Row.stamped, hp] at stamp
  obtain ⟨_, _, _, _, target, emitter, declared⟩ := deliveryStamp
  obtain ⟨_, _, _, chain, src, pool, sender⟩ := stamp
  rw [key, ← mk] at declared
  rw [← mk] at src pool sender
  refine ⟨m, hm, mk, e, he, site, key, emitter, target, _, ?_, allowed, transfer, src, pool, ?_, lo, hi⟩
  · rw [hevent, declared]
    rfl
  · have token : p.transfer.token = paymentToken := congrArg Transfer.token issued
    have to : p.transfer.recipient = m.recipient := congrArg Transfer.recipient issued
    change p.transfer.sender = m.source.pool at sender
    change p.site.chain = m.source.chain at src
    rw [← token, ← to, ← sender, ← src, ← chain]

/-- These properties concern only the submitted finite window. A second
    independently checked window can overlap it. -/
structure Settlement (t : Trace) : Prop where
  admitted : t.orders ≠ []
  funding : ∀ m ∈ t.orders, prefunded t.orders m
  located : ∀ r ∈ t.rows, r.key ∈ t.orders.map Entry.key ∧ r.stamped
  ordered : t.rows.Pairwise earlier
  orders : (t.orders.map Entry.key).Nodup
  sites : (t.rows.map Row.site).Nodup
  completed : ∀ m ∈ t.orders, m.order.Valid ∧ History m.order (history m t.rows) .closed
  paid : (t.rows.filterMap Row.paidKey).Perm (t.orders.map Entry.key)
  filled : (t.rows.filterMap Row.filledKey).Perm (t.orders.map Entry.key)
  once : (t.rows.filterMap Row.claim).Nodup
  receipts : (t.rows.filterMap Row.claim).Perm (t.rows.filterMap Row.issued)
  authorized : ∀ xs p ys, t.rows = xs ++ p :: ys →
    ∀ ref, p.claim = some ref → Authorized t.orders xs p ref
  conserved : ∀ d xs ys, t.rows = xs ++ ys →
    reserved d t xs + outgoing d Event.paid xs + outgoing d Event.returned xs = funded d t.orders
  measured : ∀ xs r ys, t.rows = xs ++ r :: ys →
    ∀ n, r.post = some n → n = reserved r.key.source t (xs ++ [r])
  isolated : ∀ m ∈ t.orders, ∀ r ∈ t.rows,
    r.transfer.chain = m.source.chain → r.transfer.recipient ≠ m.source.pool
  balances : ∀ m ∈ t.orders, ∀ xs ys, t.rows = xs ++ ys →
    movement m.source Transfer.recipient xs = 0 ∧
    reserved m.source t xs + movement m.source Transfer.sender xs =
      m.opening + movement m.source Transfer.recipient xs
  closed : ∀ m ∈ t.orders,
    outgoing m.source Event.paid t.rows + outgoing m.source Event.returned t.rows = m.opening

theorem sound {t : Trace} (h : judge t = .accepted) : Settlement t := by
  have f := facts h
  exact ⟨f.nonempty, f.funded, f.bound, f.ordered, f.unique, sites f,
    fun m hm => ⟨(f.closed m hm).1, history_iff.mp (f.closed m hm).2⟩,
    (key_permutations h).1, (key_permutations h).2, claims_once h, receipt_permutation h,
    paid_delivery h, pooled_conservation h, observed_reserve h, pool_isolation h,
    token_balance h, closed_pool h⟩

private theorem valid_scan {t : Trace} (s : Settlement t) (xs ys : List Row)
    (eq : t.rows = xs ++ ys) : scan t.orders xs ys = .accepted := by
  induction ys generalizing xs with
  | nil => rfl
  | cons r rs ih =>
    have ok : linked xs r := by
      unfold linked
      cases ref : r.claim with
      | none => trivial
      | some c =>
        obtain ⟨_, _, _, e, he, site, key, _, _, _, action, _⟩ := s.authorized xs r rs eq c ref
        exact ⟨e, he, site, key, by simp [Row.isFill, action]⟩
    have outside : r.receiver ∉ t.orders.map Entry.source := by
      intro credit
      obtain ⟨m, hm, matchDomain⟩ := List.mem_map.mp credit
      apply s.isolated m hm r (by rw [eq]; simp)
      · exact congrArg Domain.chain matchDomain.symm
      · exact congrArg Domain.pool matchDomain.symm
    have balance : backed t.orders xs r := by
      unfold backed
      cases obs : r.post with
      | none => trivial
      | some n =>
        rw [s.measured xs r rs eq n obs]
        exact s.conserved r.key.source (xs ++ [r]) rs (by simpa)
    have rest := ih (xs ++ [r]) (by simpa)
    simp [scan, ok, outside, balance, rest]

/-- Conversely, semantic authorization supplies the earlier receipt checked
    by the scan. Conservation and the measured reserve recover its balance test. -/
theorem complete {t : Trace} (s : Settlement t) : judge t = .accepted := by
  have localRuns : individually t = true := by
    apply List.all_eq_true.mpr
    intro m hm
    exact decide_eq_true ⟨(s.completed m hm).1, history_iff.mpr (s.completed m hm).2⟩
  have present : ¬t.orders.isEmpty = true := by simpa using s.admitted
  unfold judge
  rw [ite_eq_right present, ite_eq_right (not_not_intro s.orders),
    ite_eq_right (not_not_intro s.funding), ite_eq_right (not_not_intro s.located),
    ite_eq_right (not_not_intro s.ordered), ite_eq_right (not_not_intro localRuns)]
  exact valid_scan s [] t.rows rfl

/-- Report source-token amounts separately in each pool's original units. -/
structure PoolTotals where
  source : Domain
  caps : Nat
  paid : Nat
  refunded : Nat
  deriving Repr, DecidableEq

def pools (t : Trace) : List PoolTotals :=
  (t.orders.map Entry.source).eraseDups.map fun d =>
    ⟨d, funded d t.orders, outgoing d Event.paid t.rows, outgoing d Event.returned t.rows⟩

structure Counts where
  orders : Nat
  rows : Nat
  fills : Nat
  payments : Nat
  distinctClaims : Nat
  refunds : Nat
  deriving Repr, DecidableEq

def counts (t : Trace) : Counts :=
  let refs := t.rows.filterMap Row.claim
  ⟨t.orders.length, t.rows.length, (t.rows.filterMap Row.issued).length,
    refs.length, refs.eraseDups.length, total Event.refunds (t.rows.map Row.event)⟩

/-- On a bad acknowledgement, distinguish a missing delivery, a foreign
    owner and a locator already used by an earlier payment. -/
structure ReceiptConflict where
  pay : Key
  claim : Site
  delivery : Option Key
  earlierPayment : Option Nat
  deriving Repr, DecidableEq

def receiptAt (t : Trace) (i : Nat) : Option ReceiptConflict := do
  let p ← t.rows[i]?
  let ref ← p.claim
  let seen := t.rows.take i
  return ⟨p.key, ref, (seen.find? (fun e => e.issued == some ref)).map Row.key,
    seen.findIdx? (fun e => e.claim == some ref)⟩

structure PoolCredit where
  source : Key
  receiver : Domain
  amount : Nat
  deriving Repr, DecidableEq

def creditAt (t : Trace) (i : Nat) : Option PoolCredit := do
  let r ← t.rows[i]?
  guard (r.receiver ∈ t.orders.map Entry.source)
  return ⟨r.key, r.receiver, r.transfer.amount⟩

structure BalanceConflict where
  source : Domain
  observed : Nat
  expected : Nat
  deriving Repr, DecidableEq

/-- Compute the comparison value from order phases, independently of the
    verifier's running sum of token transfers. -/
def balanceAt (t : Trace) (i : Nat) : Option BalanceConflict := do
  let r ← t.rows[i]?
  let observed ← r.post
  return ⟨r.key.source, observed, reserved r.key.source t (t.rows.take (i+1))⟩

end Intents.Batch
