# Hook-Based Defense Against JIT Liquidity Attacks

This project studies how Uniswap v4 hook contracts can be used to mitigate Just-in-Time liquidity attacks and improve outcomes for long-term liquidity providers.

## DeX

Decentralized exchanges (DeXes) are onchain trading venues where swaps are executed by smart contracts rather than centralized order books. In automated market makers, liquidity providers deposit assets into pools and traders pay fees when swapping against that liquidity.

## Uniswap v4

Uniswap v4 extends the AMM model with a programmable `PoolManager` and hook-based customization. Instead of keeping all pool behavior fixed, v4 allows a pool to call an external hook contract at important lifecycle points such as:

- pool initialization
- liquidity addition
- liquidity removal
- swaps
- donations

This makes v4 a natural platform for embedding market microstructure defenses directly into the swap and liquidity lifecycle.

## Hook Contracts

A hook contract is an external smart contract implementing selected callbacks from the Uniswap v4 hook interface. Depending on its permissions, a hook can inspect pool actions and react during:

- `afterInitialize`
- `beforeAddLiquidity`
- `afterAddLiquidity`
- `beforeRemoveLiquidity`
- `afterRemoveLiquidity`
- `beforeSwap`

In this project, the main contract is [BaseJitDefenseHook.sol](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/contracts/hooks/BaseJitDefenseHook.sol). It is integrated with the official Uniswap v4 `PoolManager` test harness and uses real v4 hook callbacks rather than a local mock API.

## Definition of JIT Attacks

Just-in-Time liquidity attacks are a form of adverse selection where an actor:

1. adds liquidity immediately before a large swap,
2. captures swap fees that would otherwise go to passive LPs,
3. removes liquidity immediately after the swap.

The attacker contributes liquidity only for the short interval in which fees are generated. Economically, this transfers value from passive liquidity providers to highly reactive searchers without supporting long-term market quality.

In historical data, the pattern is approximated as a `mint -> swap -> burn` sequence with:

- short delay from liquidity addition to large swap,
- short delay from swap to liquidity removal,
- large liquidity relative to swap size,
- repeated behavior concentrated in a small set of pools and providers.

## Ways to Prevent Attacks

The project implements and evaluates several hook-based defenses:

### 1. Dynamic Fee Adjustment

When a large swap arrives shortly after fresh large liquidity has been added, the hook can raise the dynamic LP fee for that swap. This reduces the attacker's net profitability and makes fee-sniping less attractive.

### 2. Liquidity Vesting

Freshly added liquidity is locked for a vesting window. This prevents immediate exit and directly targets the classic `add -> fee capture -> remove` JIT pattern.

### 3. Commitment Scheme

Large liquidity additions must be pre-committed. This increases friction for opportunistic LP insertion and makes purely reactive liquidity placement harder.

### 4. Anti-Sniping Logic

The hook tracks recent large liquidity additions and detects suspicious timing when a large swap follows inside a short attack window. This supports preventive fee escalation and provider flagging.

## What Is Implemented

- Real Uniswap v4 hook integration in [BaseJitDefenseHook.sol](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/contracts/hooks/BaseJitDefenseHook.sol)
- Historical Dune dataset ingestion in [fetch_dune_data.py](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/scripts/fetch_dune_data.py)
- Offchain ablation analysis in [simulate_jit_defense.py](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/scripts/simulate_jit_defense.py)
- Research notebook in [jit_defense_report.ipynb](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/notebooks/jit_defense_report.ipynb)
- Foundry tests in [BaseJitDefenseHookTest.t.sol](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/test/BaseJitDefenseHookTest.t.sol)

## Dataset

Historical candidate sequences are collected from Dune query `6908769` and stored in [jit_data.csv](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/data/processed/jit_data.csv).

Each row contains a candidate `mint -> swap -> burn` sequence with fields such as:

- `pool`
- `provider`
- `mint_time`, `swap_time`, `burn_time`
- `minted_liquidity`, `burned_liquidity`
- `swap_usd`
- `minutes_mint_to_swap`
- `minutes_swap_to_burn`
- `liquidity_to_swap_ratio`
- `estimated_swap_fees_usd`
- `jit_risk_score`
- `is_likely_jit_attack`

## Experiments

The project evaluates:

- real v4 hook behavior in Foundry tests
- historical simulation on Dune-derived JIT candidates
- ablation across defense variants:
  - `dynamic_fee_only`
  - `vesting_only`
  - `commitment_only`
  - `dynamic_fee_plus_vesting`
  - `dynamic_fee_plus_commitment`
  - `vesting_plus_commitment`
  - `full_combined_defense`

## Main Results

On the current historical dataset:

- the aggregate hook-like detector reaches `74.65%` detection rate with `0.00%` false positive rate under the current heuristic labeling setup
- `commitment_only` is the cleanest standalone mechanism
- `full_combined_defense` achieves the strongest estimated attacker profit reduction and LP welfare improvement

Detailed tables and discussion are in [jit_defense_report.ipynb](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/notebooks/jit_defense_report.ipynb).

## Project Structure

- [contracts/hooks/BaseJitDefenseHook.sol](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/contracts/hooks/BaseJitDefenseHook.sol)
- [scripts/fetch_dune_data.py](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/scripts/fetch_dune_data.py)
- [scripts/simulate_jit_defense.py](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/scripts/simulate_jit_defense.py)
- [test/BaseJitDefenseHookTest.t.sol](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/test/BaseJitDefenseHookTest.t.sol)
- [queries/dune_jit_detection_query.sql](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/queries/dune_jit_detection_query.sql)
- [notebooks/jit_defense_report.ipynb](/Users/artemijrubcov/Artem_Education/Распределенные финансы/jit-defense-project/notebooks/jit_defense_report.ipynb)

## Initialization and Run

Fetch the latest Dune dataset:

```bash
export DUNE_API_KEY='...'
python3 scripts/fetch_dune_data.py --query-id 6908769 --use-latest
```

Run the simulation:

```bash
python3 scripts/simulate_jit_defense.py
```

Run tests:

```bash
forge test --offline
```

Open the research notebook:

```bash
jupyter notebook notebooks/jit_defense_report.ipynb
```

## Tests

The Foundry suite validates:

- dynamic-fee initialization through the real v4 hook lifecycle
- commitment-gated liquidity additions
- vesting-based prevention of immediate liquidity withdrawal
- dynamic fee escalation on suspicious swap timing
- behavior of the combined defense under the official Uniswap v4 test harness

## Limitations

- The historical labels are heuristic Dune labels, not absolute onchain ground truth.
- The hook currently implements strong preventive heuristics rather than a complete formal JIT proof engine.
- Economic metrics in the simulation are model-based estimates.
- The current dataset is concentrated in a limited set of pools and providers.

## Conclusion

The project shows that Uniswap v4 hooks can be used to embed anti-JIT logic directly into the pool lifecycle. Commitment gating provides the cleanest standalone defense, while the full combined defense provides the strongest estimated reduction in attacker profitability and the largest LP welfare improvement.
