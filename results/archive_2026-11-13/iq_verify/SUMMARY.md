# IQ sweep dimension - verification, 2026-11-13 22:51:59

git a44e7c8 docker

All checks passed. Logs in this directory, raw gem5 output under
results/iq_run, results/iq_spot and results/iq_def|iq_one|iq_sel.

| # | check | result |
|---|-------|--------|
| 1 | default plan arm/test count | 90 arms, 450 tests, 90 distinct names |
| 2 | fcs derivation per IQ | iq32->5, iq64->8, iq128->16 |
| 3 | IQ_SIZES=32 collapses to old plan | 30 arms, 150 tests, 0 _iq suffixes |
| 4 | every WIB arm has a same-IQ control | 0 missing |
| 5 | ONLY/SKIP on 450-test plan | selected 9, matches expected set |
| 6 | 9-test real run, all IQ sizes | 9/9 exit 0 |
| 7 | summary.csv iq column | correct for all 9 rows |
| 8 | forwardComSize reached gem5 | matches derivation in config.ini |
| 9 | spot-check of real default plan | 4/4 exit 0, incl. test 450 |
| 10 | --forward-com-size 5 is neutral | 0 differing stat lines |

## Headline numbers (mcf_s, 1M detailed insts, ROB 1024)

| IQ | WIB off | WIB 256 | WIB 1024 |
|----|---------|---------|----------|
| 32 | 0.303897 | 0.334126 | 0.334065 |
| 64 | 0.328932 | 0.335381 | 0.334896 |
| 128 | 0.335999 | 0.336845 | 0.336707 |

WIB gain over the same-IQ control: +9.9% at IQ 32, +2.0% at IQ 64,
+0.25% at IQ 128. The WIB and a larger IQ buy the same thing, so the
case for the WIB is cost, not peak IPC.
