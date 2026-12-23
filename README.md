# AgentWallet-Guard

A smart account whose session key cannot lose more than a signed budget per time window, even if the agent that holds the key is fully compromised.

| Path | Content |
|---|---|
| `contracts/src/LossBound.sol` | validator and hook: call rules, two-sided meter with certificates, window ledger, registration of payment signatures, gas allowance |
| `contracts/src/GuardedAccount.sol` | minimal ERC-4337 account that runs every session operation inside the hook |
| `contracts/test/variants` | baseline limits and versions with one rule removed |
| `contracts/test` | unit and property tests, tests through the reference entry point, attack campaign, tests against the unmodified code of Enzyme and dHEDGE |
| `analysis` | data collection, evaluation, and figures |
| `dataset/feeds` | round history of the Chainlink feeds used in the paper |
| `results` | measured values and figures |

## Run

Linux or WSL, with `git`, `curl`, `node`, and Python 3.11 or later.

```bash
bash scripts/setup.sh     # pinned Foundry, solc, libraries, and baseline sources, all inside this folder
bash scripts/test.sh      # tests
bash scripts/rq1.sh       # oracle error (downloads about 1.5 GB of exchange prices)
bash scripts/rq2.sh       # attacks (JOBS, SEEDS, and EVALS can be set)
bash scripts/rq3.sh       # gas
```

No script sends a transaction to a live network. The code has not been audited and must not hold real funds.
