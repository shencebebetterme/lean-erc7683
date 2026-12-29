-- Input SHA-256 4bf1d264bde3b98a197d593aaf64906223e8542186c2979a62b363619a466aef (checked outside Lean)
import Intents.Batch

namespace BatchReplay
set_option maxRecDepth 32768
set_option maxHeartbeats 10000000

def sample : Intents.Batch.Trace :=
    { orders := [{ source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 },
                   order := { id := 42,
                              maker := 974334424887268612135789888477522013103955028650,
                              beneficiary := 1071767867375995473349368877325274214414350531515,
                              units := 1000,
                              minimum := 101,
                              cap := 110,
                              fromTime := 1700000000,
                              untilTime := 1700000060 },
                   recipient := 1169201309864722334562947866173026415724746034380,
                   opening := 174 },
                 { source := { chain := 137, pool := 97433442488726861213578988847752201310395502865 },
                   order := { id := 42,
                              maker := 974334424887268612135789888477522013103955028650,
                              beneficiary := 1071767867375995473349368877325274214414350531515,
                              units := 1000,
                              minimum := 101,
                              cap := 140,
                              fromTime := 1700000000,
                              untilTime := 1700000060 },
                   recipient := 1169201309864722334562947866173026415724746034380,
                   opening := 140 },
                 { source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 },
                   order := { id := 7,
                              maker := 974334424887268612135789888477522013103955028650,
                              beneficiary := 1071767867375995473349368877325274214414350531515,
                              units := 850,
                              minimum := 60,
                              cap := 64,
                              fromTime := 1700000000,
                              untilTime := 1700000060 },
                   recipient := 1364068194842176056990105843868530818345537040110,
                   opening := 174 }],
      rows := [{ key := { source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 }, id := 42 },
                 site := { chain := 10, call := 6, logIndex := 1 },
                 emitter := 292300327466180583640736966543256603931186508595,
                 transfer := { chain := 10,
                               token := 389733769954907444854315955391008805241582011460,
                               sender := 1266634752353449195776526855020778617035141537245,
                               recipient := 1071767867375995473349368877325274214414350531515,
                               amount := 1000 },
                 action := Intents.Batch.Action.fill
                             { chain := 1, pool := 97433442488726861213578988847752201310395502865 }
                             { chain := 10,
                               target := 292300327466180583640736966543256603931186508595,
                               caller := 1266634752353449195776526855020778617035141537245,
                               arguments := [42, 1071767867375995473349368877325274214414350531515, 1000,
                                             1169201309864722334562947866173026415724746034380],
                               timestamp := 1700000006,
                               balance := 2850,
                               allowance := 2850 } },
               { key := { source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 }, id := 7 },
                 site := { chain := 10, call := 7, logIndex := 1 },
                 emitter := 292300327466180583640736966543256603931186508595,
                 transfer := { chain := 10,
                               token := 389733769954907444854315955391008805241582011460,
                               sender := 1266634752353449195776526855020778617035141537245,
                               recipient := 1071767867375995473349368877325274214414350531515,
                               amount := 850 },
                 action := Intents.Batch.Action.fill
                             { chain := 1, pool := 97433442488726861213578988847752201310395502865 }
                             { chain := 10,
                               target := 292300327466180583640736966543256603931186508595,
                               caller := 1266634752353449195776526855020778617035141537245,
                               arguments := [7, 1071767867375995473349368877325274214414350531515, 850,
                                             1364068194842176056990105843868530818345537040110],
                               timestamp := 1700000007,
                               balance := 1850,
                               allowance := 1850 } },
               { key := { source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 }, id := 7 },
                 site := { chain := 1, call := 5, logIndex := 1 },
                 emitter := 97433442488726861213578988847752201310395502865,
                 transfer := { chain := 1,
                               token := 194866884977453722427157977695504402620791005730,
                               sender := 97433442488726861213578988847752201310395502865,
                               recipient := 1364068194842176056990105843868530818345537040110,
                               amount := 64 },
                 action := Intents.Batch.Action.pay { chain := 10, call := 7, logIndex := 1 } 110 },
               { key := { source := { chain := 137, pool := 97433442488726861213578988847752201310395502865 }, id := 42 },
                 site := { chain := 10, call := 8, logIndex := 1 },
                 emitter := 292300327466180583640736966543256603931186508595,
                 transfer := { chain := 10,
                               token := 389733769954907444854315955391008805241582011460,
                               sender := 1266634752353449195776526855020778617035141537245,
                               recipient := 1071767867375995473349368877325274214414350531515,
                               amount := 1000 },
                 action := Intents.Batch.Action.fill
                             { chain := 137, pool := 97433442488726861213578988847752201310395502865 }
                             { chain := 10,
                               target := 292300327466180583640736966543256603931186508595,
                               caller := 1266634752353449195776526855020778617035141537245,
                               arguments := [42, 1071767867375995473349368877325274214414350531515, 1000,
                                             1169201309864722334562947866173026415724746034380],
                               timestamp := 1700000008,
                               balance := 1000,
                               allowance := 1000 } },
               { key := { source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 }, id := 42 },
                 site := { chain := 1, call := 6, logIndex := 1 },
                 emitter := 97433442488726861213578988847752201310395502865,
                 transfer := { chain := 1,
                               token := 194866884977453722427157977695504402620791005730,
                               sender := 97433442488726861213578988847752201310395502865,
                               recipient := 1169201309864722334562947866173026415724746034380,
                               amount := 101 },
                 action := Intents.Batch.Action.pay { chain := 10, call := 6, logIndex := 1 } 9 },
               { key := { source := { chain := 137, pool := 97433442488726861213578988847752201310395502865 }, id := 42 },
                 site := { chain := 137, call := 3, logIndex := 1 },
                 emitter := 97433442488726861213578988847752201310395502865,
                 transfer := { chain := 137,
                               token := 194866884977453722427157977695504402620791005730,
                               sender := 97433442488726861213578988847752201310395502865,
                               recipient := 1169201309864722334562947866173026415724746034380,
                               amount := 101 },
                 action := Intents.Batch.Action.pay { chain := 10, call := 6, logIndex := 1 } 39 },
               { key := { source := { chain := 137, pool := 97433442488726861213578988847752201310395502865 }, id := 42 },
                 site := { chain := 137, call := 4, logIndex := 1 },
                 emitter := 97433442488726861213578988847752201310395502865,
                 transfer := { chain := 137,
                               token := 194866884977453722427157977695504402620791005730,
                               sender := 97433442488726861213578988847752201310395502865,
                               recipient := 974334424887268612135789888477522013103955028650,
                               amount := 39 },
                 action := Intents.Batch.Action.refund 0 },
               { key := { source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 }, id := 42 },
                 site := { chain := 1, call := 7, logIndex := 1 },
                 emitter := 97433442488726861213578988847752201310395502865,
                 transfer := { chain := 1,
                               token := 194866884977453722427157977695504402620791005730,
                               sender := 97433442488726861213578988847752201310395502865,
                               recipient := 974334424887268612135789888477522013103955028650,
                               amount := 9 },
                 action := Intents.Batch.Action.refund 0 }] }

theorem diagnosed : Intents.Batch.judge sample = Intents.Batch.Verdict.foreignDelivery 5 := by decide +kernel

theorem rejected : Intents.Batch.judge sample ≠ .accepted := by
  rw [diagnosed]
  decide +kernel

theorem violates : ¬Intents.Batch.Settlement sample :=
  fun s => rejected (Intents.Batch.complete s)

theorem conflict : Intents.Batch.receiptAt sample 5 =
    some { pay := { source := { chain := 137, pool := 97433442488726861213578988847752201310395502865 }, id := 42 }, claim := { chain := 10, call := 6, logIndex := 1 }, delivery := some { source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 }, id := 42 }, earlierPayment := some 4 } := by decide +kernel

theorem reused : ¬(sample.rows.filterMap Intents.Batch.Row.claim).Nodup := by
  decide +kernel

theorem isolated : Intents.Batch.individually sample = true := by decide +kernel

theorem measures : Intents.Batch.counts sample =
    { orders := 3, rows := 8, fills := 3, payments := 3, distinctClaims := 2, refunds := 2 } ∧
    Intents.Batch.pools sample =
    [{ source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 },
       caps := 174,
       paid := 165,
       refunded := 9 },
     { source := { chain := 137, pool := 97433442488726861213578988847752201310395502865 },
       caps := 140,
       paid := 101,
       refunded := 39 }] := by decide +kernel

end BatchReplay
