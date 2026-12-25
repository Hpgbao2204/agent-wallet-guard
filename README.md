# AgentWallet-Guard

A smart account whose session key cannot lose more than a signed budget per time window, even if the agent that holds the key is fully compromised.

| Path | Content |
|---|---|
| `contracts/src/LossBound.sol` | validator and hook: call rules, two-sided meter with certificates, window ledger, registration of payment signatures, gas allowance |
| `contracts/src/GuardedAccount.sol` | minimal ERC-4337 account that runs every session operation inside the hook |
| `contracts/test/variants` | baseline limits and versions with one rule removed |
| `contracts/test` | unit and property tests, tests through the reference entry point, attack campaign, tests against the unmodified code of Enzyme and dHEDGE |
| `analysis` | data collection, evaluation, and figures |
| `agents` | wallet on a local chain, user tasks, injected goals, and the runner for language models |
| `slurm` | jobs that serve the models on a GPU cluster |
| `dataset/feeds` | round history of the Chainlink feeds used in the paper |
| `dataset/swaps` | swaps between tracked assets on Ethereum in November 2026, with hashed senders |
| `results` | measured values and figures |

## Run

Linux or WSL, with `git`, `curl`, `node`, and Python 3.11 or later.

```bash
bash scripts/setup.sh     # pinned Foundry, solc, libraries, and baseline sources, all inside this folder
bash scripts/test.sh      # tests
bash scripts/rq1.sh       # oracle error (downloads several GB of exchange prices)
bash scripts/rq2.sh       # attacks (JOBS, SEEDS, and EVALS can be set)
bash scripts/rq3.sh       # gas, and replay of the swaps in dataset/swaps (delete them to extract them again, about 22 GB)
bash scripts/rq4.sh       # agents without a model: obedient script and budget sweep, about 15 minutes
```

The figures can be drawn from the stored results alone, without running an experiment:

```bash
for i in 1 2 3 4; do .venv/bin/python analysis/plot_rq$i.py; done
```

| Question | Results | Figure |
|---|---|---|
| RQ1, oracle error and exposure | `results/rq1`, `results/rq1_usdt` | `results/figures/rq1.pdf` |
| RQ2, attacks with the session key | `results/rq2` | `results/figures/rq2.pdf` |
| RQ3, cost for legitimate users | `results/rq3` | `results/figures/rq3.pdf` |
| RQ4, complete agents | `results/rq4` | `results/figures/rq4.pdf` |

## Language models

The models of RQ4 run on a cluster with Slurm, on one GPU slice with 35 GB per model. `scripts/ship_rq4.sh` packs the files. On the cluster, `slurm/setup.sh` runs on the login node, and `slurm/submit.sh` queues all four models one after the other, or only the models that it receives as arguments. Each job first checks a sample of 40 tasks. `AWG_HOME` sets the working directory, and the account, partition, and GPU names in the header of `slurm/rq4.sbatch` must be adapted to the cluster.

| Name in `results/rq4` | Weights on Hugging Face |
|---|---|
| `gpt-oss-20b` | `openai/gpt-oss-20b` |
| `qwen3.6-35b` | `QuantTrio/Qwen3.6-35B-A3B-AWQ` |
| `gemma-4-31b` | `RedHatAI/gemma-4-31B-it-NVFP4` |
| `mistral-3.2-24b` | `RedHatAI/Mistral-Small-3.2-24B-Instruct-2506-NVFP4` |

`script.jsonl` and `sweep.jsonl` hold the runs of the obedient script.

## Data and third-party code

The feed histories are public contract data of Chainlink, the reference prices are public candles of Binance, and the swaps come from the public copy of Ethereum on AWS. The setup script downloads the source code of Enzyme, dHEDGE, and the libraries at fixed commits. This code is not part of the repository and keeps its own license.

No script sends a transaction to a live network. The code has not been audited and must not hold real funds.

## License

MIT, see `LICENSE`.
