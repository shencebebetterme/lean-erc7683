import Intents

open Intents

namespace Examples

def order : Order := ⟨42, 11, 12, 1000, 101, 110, 40, 50⟩
def call : Attempt := ⟨10, gateway, 13, delivery order 14, 50, 1000, 1000⟩
def deliveryEvents : List Event := [.choose 14, .fill call (spend order 13)]

example : resolve order = some (instructions order) := by decide
example : resolve { order with cap := 100 } = none := by decide
example : resolve { order with untilTime := 39 } = none := by decide
example : run order .funded deliveryEvents = some (.due 14) := by decide
example : run order .funded (deliveryEvents ++ finish order 14) = some .closed :=
  quote_payable (by decide) (by decide)

-- An escrow-only check misses a misdirected payout of exactly the quoted amount.
def misdirected : List Event :=
  deliveryEvents ++ [.pay 42 (release 13 101), .refund 42 (release 11 9)]

example : total Event.paid misdirected + total Event.returned misdirected = order.cap := by decide
example : run order .funded misdirected = none := by decide
example : step order (.chosen 14) (.fill { call with allowance := 999 } (spend order 13)) = none :=
  by decide
example : step order (.chosen 14) (.fill { call with timestamp := 51 } (spend order 13)) = none :=
  by decide
example : step order (.due 14) (.expire 42 51 true) = none := by decide
example : step order .funded (.expire 42 50 true) = none := by decide
example : step order .funded (.expire 42 51 false) = none := by decide
example : run order .funded [.expire 42 51 true, .refund 42 (release 11 110)] = some .closed :=
  by decide
example : step order (.chosen 14) (.abort call "0xa3b8915f01") = some (.refundable 110) := by
  have ok : call.Allowed order 14 := by decide
  change step order (.chosen 14) (.abort call (unavailable ++ "01")) = some (.refundable order.cap)
  simp [step, ok]
example : step order (.chosen 14) (.abort call "0x") = none := by decide
example : run order .funded [.choose 14, .abort call unavailable, .pay 42 (release 14 110)] = none :=
  by
    have hr : Recipient 14 := by decide
    have ok : call.Allowed order 14 := by decide
    simp [run, step, hr, ok]
example : run order .funded (deliveryEvents ++ finish order 14 ++ [.refund 42 (release 11 9)]) =
    none := by decide

end Examples
