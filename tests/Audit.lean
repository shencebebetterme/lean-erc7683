import Intents
import Main
import Lean

#print axioms Intents.resolve_iff
#print axioms Intents.funded_quote
#print axioms Intents.dependencies
#print axioms Intents.instantiate
#print axioms Intents.step_balance
#print axioms Intents.conservation
#print axioms Intents.settlement_balance
#print axioms Intents.at_most_once
#print axioms Intents.abort_no_payment
#print axioms Intents.history_iff
#print axioms Intents.disposition
#print axioms Intents.payment_requires_fill
#print axioms Intents.refund_requires_cause
#print axioms Intents.quote_payable
#print axioms Intents.check_iff
#print axioms Intents.checked_accounting
#print axioms Intents.checked_payment
#print axioms Intents.delivery_settles
#print axioms Intents.checkWith_iff
#print axioms Intents.ABI.abort_policy
#print axioms Intents.delivery_units
#print axioms Intents.checked_prefixes
#print axioms Intents.checked_recipient

-- Include auxiliary theorems and generated declarations.
open Lean in
run_cmd do
  let header := (← getEnv).header
  let mut count : Nat := 0
  for mod in header.moduleNames, data in header.moduleData do
    if mod.getRoot == `Intents || mod == `Main then
      for decl in data.constants do
        if decl.isAxiom then throwError "unexpected axiom declaration {decl.name}"
        if decl.isTheorem then
          count := count + 1
          for dep in ← collectAxioms decl.name do
            unless [``propext, ``Classical.choice, ``Quot.sound].contains dep do
              throwError "unexpected axiom {dep} in {decl.name}"
  if count == 0 then throwError "no imported theorems"
  logInfo m!"Audited {count} theorems including generated declarations"

#print axioms Intents.Batch.key_permutations
#print axioms Intents.Batch.claims_once
#print axioms Intents.Batch.receipt_permutation
#print axioms Intents.Batch.paid_delivery
#print axioms Intents.Batch.prefix_accounting
#print axioms Intents.Batch.pooled_conservation
#print axioms Intents.Batch.observed_reserve
#print axioms Intents.Batch.closed_pool
#print axioms Intents.Batch.pool_isolation
#print axioms Intents.Batch.token_balance
#print axioms Intents.Batch.token_closed
#print axioms Intents.Batch.sound
#print axioms Intents.Batch.complete
