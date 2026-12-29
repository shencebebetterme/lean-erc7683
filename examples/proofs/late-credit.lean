-- Input SHA-256 424380647ea929aa21687f71ccea9720e584c08927a48d9c2023ec3c6fc301fd (checked outside Lean)
import Intents.Batch

namespace BatchReplay
set_option maxRecDepth 32768
set_option maxHeartbeats 10000000

def sample : Intents.Batch.Trace :=
    { orders := [{ source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 },
                   order := { id := 7,
                              maker := 974334424887268612135789888477522013103955028650,
                              beneficiary := 1071767867375995473349368877325274214414350531515,
                              units := 850,
                              minimum := 60,
                              cap := 64,
                              fromTime := 1700000000,
                              untilTime := 1700000060 },
                   recipient := 1364068194842176056990105843868530818345537040110,
                   opening := 64 },
                 { source := { chain := 1, pool := 1364068194842176056990105843868530818345537040110 },
                   order := { id := 42,
                              maker := 974334424887268612135789888477522013103955028650,
                              beneficiary := 1071767867375995473349368877325274214414350531515,
                              units := 1000,
                              minimum := 101,
                              cap := 101,
                              fromTime := 1700000000,
                              untilTime := 1700000060 },
                   recipient := 1169201309864722334562947866173026415724746034380,
                   opening := 101 }],
      rows := [{ key := { source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 }, id := 7 },
                 site := { chain := 10, call := 5, logIndex := 1 },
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
                               timestamp := 1700000005,
                               balance := 1850,
                               allowance := 1850 } },
               { key := { source := { chain := 1, pool := 1364068194842176056990105843868530818345537040110 }, id := 42 },
                 site := { chain := 10, call := 6, logIndex := 1 },
                 emitter := 292300327466180583640736966543256603931186508595,
                 transfer := { chain := 10,
                               token := 389733769954907444854315955391008805241582011460,
                               sender := 1266634752353449195776526855020778617035141537245,
                               recipient := 1071767867375995473349368877325274214414350531515,
                               amount := 1000 },
                 action := Intents.Batch.Action.fill
                             { chain := 1, pool := 1364068194842176056990105843868530818345537040110 }
                             { chain := 10,
                               target := 292300327466180583640736966543256603931186508595,
                               caller := 1266634752353449195776526855020778617035141537245,
                               arguments := [42, 1071767867375995473349368877325274214414350531515, 1000,
                                             1169201309864722334562947866173026415724746034380],
                               timestamp := 1700000006,
                               balance := 1000,
                               allowance := 1000 } },
               { key := { source := { chain := 1, pool := 1364068194842176056990105843868530818345537040110 }, id := 42 },
                 site := { chain := 1, call := 5, logIndex := 1 },
                 emitter := 1364068194842176056990105843868530818345537040110,
                 transfer := { chain := 1,
                               token := 194866884977453722427157977695504402620791005730,
                               sender := 1364068194842176056990105843868530818345537040110,
                               recipient := 1169201309864722334562947866173026415724746034380,
                               amount := 101 },
                 action := Intents.Batch.Action.pay { chain := 10, call := 6, logIndex := 1 } 0 },
               { key := { source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 }, id := 7 },
                 site := { chain := 1, call := 6, logIndex := 1 },
                 emitter := 97433442488726861213578988847752201310395502865,
                 transfer := { chain := 1,
                               token := 194866884977453722427157977695504402620791005730,
                               sender := 97433442488726861213578988847752201310395502865,
                               recipient := 1364068194842176056990105843868530818345537040110,
                               amount := 64 },
                 action := Intents.Batch.Action.pay { chain := 10, call := 5, logIndex := 1 } 0 }] }

theorem diagnosed : Intents.Batch.judge sample = Intents.Batch.Verdict.poolCredit 3 := by decide +kernel

theorem rejected : Intents.Batch.judge sample ≠ .accepted := by
  rw [diagnosed]
  decide +kernel

theorem violates : ¬Intents.Batch.Settlement sample :=
  fun s => rejected (Intents.Batch.complete s)

theorem conflict : Intents.Batch.creditAt sample 3 =
    some { source := { source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 }, id := 7 }, receiver := { chain := 1, pool := 1364068194842176056990105843868530818345537040110 }, amount := 64 } := by decide +kernel

theorem isolated : Intents.Batch.individually sample = true := by decide +kernel

theorem measures : Intents.Batch.counts sample =
    { orders := 2, rows := 4, fills := 2, payments := 2, distinctClaims := 2, refunds := 0 } ∧
    Intents.Batch.pools sample =
    [{ source := { chain := 1, pool := 97433442488726861213578988847752201310395502865 },
       caps := 64,
       paid := 64,
       refunded := 0 },
     { source := { chain := 1, pool := 1364068194842176056990105843868530818345537040110 },
       caps := 101,
       paid := 101,
       refunded := 0 }] := by decide +kernel

end BatchReplay
