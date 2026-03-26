#!/usr/bin/env python3
from __future__ import annotations

import csv
from dataclasses import dataclass
from pathlib import Path

import pandas as pd


DATASET = Path("data/processed/jit_data.csv")
BPS_SCALE = 10_000


@dataclass
class Metrics:
    rows: int = 0
    true_positives: int = 0
    true_negatives: int = 0
    false_positives: int = 0
    false_negatives: int = 0
    baseline_attacker_profit: float = 0.0
    defended_attacker_profit: float = 0.0
    baseline_lp_fees: float = 0.0
    defended_lp_fees: float = 0.0
    flagged_by_hook: int = 0
    ground_truth_attacks: int = 0


@dataclass(frozen=True)
class DefenseVariant:
    name: str
    dynamic_fee: bool
    vesting: bool
    commitment: bool


def as_bool(value: str) -> bool:
    return value.strip().lower() == "true"


def as_float(value: str) -> float:
    return float(value) if value not in ("", "null", "None") else 0.0


def hook_detects_jit(row: dict[str, str]) -> bool:
    minutes_mint_to_swap = as_float(row["minutes_mint_to_swap"])
    minutes_swap_to_burn = as_float(row["minutes_swap_to_burn"])
    liquidity_to_swap_ratio = as_float(row["liquidity_to_swap_ratio"])
    swap_usd = as_float(row["swap_usd"])
    risk_score = row["jit_risk_score"].strip().upper()

    recent_add = minutes_mint_to_swap <= 10
    rapid_exit = minutes_swap_to_burn <= 10
    large_swap = swap_usd >= 100_000
    oversized_liquidity = liquidity_to_swap_ratio >= 0.50
    severe_pattern = risk_score in {"MEDIUM", "HIGH"}

    return large_swap and ((recent_add and rapid_exit and oversized_liquidity) or severe_pattern)


def triggers_dynamic_fee(row: dict[str, str]) -> bool:
    return as_float(row["swap_usd"]) >= 100_000 and as_float(row["minutes_mint_to_swap"]) <= 10


def triggers_vesting(row: dict[str, str]) -> bool:
    return as_float(row["minutes_swap_to_burn"]) <= 10


def triggers_commitment(row: dict[str, str]) -> bool:
    return as_float(row["minutes_mint_to_swap"]) <= 10 and as_float(row["liquidity_to_swap_ratio"]) >= 0.50


def estimate_attacker_capture(row: dict[str, str], is_attack: bool) -> float:
    swap_fee_usd = as_float(row["estimated_swap_fees_usd"])
    if not is_attack:
        return swap_fee_usd * 0.05

    risk_score = row["jit_risk_score"].strip().upper()
    if risk_score == "HIGH":
        return swap_fee_usd * 0.80
    if risk_score == "MEDIUM":
        return swap_fee_usd * 0.65
    return swap_fee_usd * 0.45


def estimate_profitability_cut(row: dict[str, str]) -> float:
    risk_score = row["jit_risk_score"].strip().upper()
    minutes_mint_to_swap = as_float(row["minutes_mint_to_swap"])
    minutes_swap_to_burn = as_float(row["minutes_swap_to_burn"])

    if risk_score == "HIGH":
        return 0.85
    if risk_score == "MEDIUM":
        return 0.65
    if minutes_mint_to_swap <= 5 and minutes_swap_to_burn <= 5:
        return 0.50
    return 0.30


def estimate_lp_fee_recovery(row: dict[str, str]) -> float:
    risk_score = row["jit_risk_score"].strip().upper()
    if risk_score == "HIGH":
        return 0.70
    if risk_score == "MEDIUM":
        return 0.50
    return 0.25


def estimate_variant_profitability_cut(row: dict[str, str], variant: DefenseVariant) -> float:
    cut = 0.0
    if variant.dynamic_fee and triggers_dynamic_fee(row):
        cut += 0.30
    if variant.vesting and triggers_vesting(row):
        cut += 0.20
    if variant.commitment and triggers_commitment(row):
        cut += 0.25
    return min(cut, 0.90)


def estimate_variant_lp_recovery(row: dict[str, str], variant: DefenseVariant) -> float:
    recovery = 0.0
    if variant.dynamic_fee and triggers_dynamic_fee(row):
        recovery += 0.25
    if variant.vesting and triggers_vesting(row):
        recovery += 0.15
    if variant.commitment and triggers_commitment(row):
        recovery += 0.20
    return min(recovery, 0.85)


def variant_flags_attack(row: dict[str, str], variant: DefenseVariant) -> bool:
    signals = 0
    if variant.dynamic_fee and triggers_dynamic_fee(row):
        signals += 1
    if variant.vesting and triggers_vesting(row):
        signals += 1
    if variant.commitment and triggers_commitment(row):
        signals += 1
    return signals > 0


def rate(numerator: int, denominator: int) -> float:
    return numerator / denominator if denominator else 0.0


def pct_change(before: float, after: float) -> float:
    if before == 0:
        return 0.0
    return (after - before) / before


def load_rows(dataset: Path = DATASET) -> list[dict[str, str]]:
    if not dataset.exists():
        raise FileNotFoundError(f"Dataset not found: {dataset}")
    with dataset.open(newline="", encoding="utf-8") as handle:
        return list(csv.DictReader(handle))


def default_variants() -> list[DefenseVariant]:
    return [
        DefenseVariant("dynamic_fee_only", True, False, False),
        DefenseVariant("vesting_only", False, True, False),
        DefenseVariant("commitment_only", False, False, True),
        DefenseVariant("dynamic_fee_plus_vesting", True, True, False),
        DefenseVariant("dynamic_fee_plus_commitment", True, False, True),
        DefenseVariant("vesting_plus_commitment", False, True, True),
        DefenseVariant("full_combined_defense", True, True, True),
    ]


def compute_ablation(dataset: Path = DATASET) -> tuple[dict[str, object], pd.DataFrame]:
    rows = load_rows(dataset)

    variants = default_variants()

    aggregate_metrics = Metrics()
    scenario_metrics = {variant.name: Metrics() for variant in variants}
    unique_pools: set[str] = set()
    unique_pairs: set[str] = set()
    unique_providers: set[str] = set()

    for row in rows:
        aggregate_metrics.rows += 1
        unique_pools.add(row["pool"])
        unique_pairs.add(row["token_pair"])
        unique_providers.add(row["provider"])

        ground_truth = as_bool(row["is_likely_jit_attack"])
        predicted = hook_detects_jit(row)

        if ground_truth:
            aggregate_metrics.ground_truth_attacks += 1

        if predicted:
            aggregate_metrics.flagged_by_hook += 1

        if predicted and ground_truth:
            aggregate_metrics.true_positives += 1
        elif predicted and not ground_truth:
            aggregate_metrics.false_positives += 1
        elif not predicted and ground_truth:
            aggregate_metrics.false_negatives += 1
        else:
            aggregate_metrics.true_negatives += 1

        swap_fee_usd = as_float(row["estimated_swap_fees_usd"])
        attacker_capture_before = estimate_attacker_capture(row, ground_truth)
        lp_capture_before = max(swap_fee_usd - attacker_capture_before, 0.0)

        aggregate_metrics.baseline_attacker_profit += attacker_capture_before
        aggregate_metrics.baseline_lp_fees += lp_capture_before

        if predicted and ground_truth:
            profitability_cut = estimate_profitability_cut(row)
            recovered_for_lps = attacker_capture_before * estimate_lp_fee_recovery(row)
            aggregate_metrics.defended_attacker_profit += attacker_capture_before * (1.0 - profitability_cut)
            aggregate_metrics.defended_lp_fees += lp_capture_before + recovered_for_lps
        else:
            aggregate_metrics.defended_attacker_profit += attacker_capture_before
            aggregate_metrics.defended_lp_fees += lp_capture_before

        for variant in variants:
            metrics = scenario_metrics[variant.name]
            metrics.rows += 1
            if ground_truth:
                metrics.ground_truth_attacks += 1

            flagged = variant_flags_attack(row, variant)
            if flagged:
                metrics.flagged_by_hook += 1

            if flagged and ground_truth:
                metrics.true_positives += 1
            elif flagged and not ground_truth:
                metrics.false_positives += 1
            elif not flagged and ground_truth:
                metrics.false_negatives += 1
            else:
                metrics.true_negatives += 1

            metrics.baseline_attacker_profit += attacker_capture_before
            metrics.baseline_lp_fees += lp_capture_before

            if flagged and ground_truth:
                cut = estimate_variant_profitability_cut(row, variant)
                recovery = attacker_capture_before * estimate_variant_lp_recovery(row, variant)
                metrics.defended_attacker_profit += attacker_capture_before * (1.0 - cut)
                metrics.defended_lp_fees += lp_capture_before + recovery
            else:
                metrics.defended_attacker_profit += attacker_capture_before
                metrics.defended_lp_fees += lp_capture_before

    detection_rate = rate(
        aggregate_metrics.true_positives, aggregate_metrics.true_positives + aggregate_metrics.false_negatives
    )
    false_positive_rate = rate(
        aggregate_metrics.false_positives, aggregate_metrics.false_positives + aggregate_metrics.true_negatives
    )
    precision = rate(aggregate_metrics.true_positives, aggregate_metrics.true_positives + aggregate_metrics.false_positives)
    attacker_profit_cut = -pct_change(
        aggregate_metrics.baseline_attacker_profit, aggregate_metrics.defended_attacker_profit
    )
    lp_welfare_gain = pct_change(aggregate_metrics.baseline_lp_fees, aggregate_metrics.defended_lp_fees)

    summary = {
        "dataset": str(dataset),
        "rows": aggregate_metrics.rows,
        "unique_pools": len(unique_pools),
        "unique_pairs": len(unique_pairs),
        "unique_providers": len(unique_providers),
        "ground_truth_attacks": aggregate_metrics.ground_truth_attacks,
        "flagged_by_hook": aggregate_metrics.flagged_by_hook,
        "detection_rate": detection_rate,
        "false_positive_rate": false_positive_rate,
        "precision": precision,
        "baseline_attacker_profit_usd": aggregate_metrics.baseline_attacker_profit,
        "defended_attacker_profit_usd": aggregate_metrics.defended_attacker_profit,
        "estimated_attacker_profit_cut": attacker_profit_cut,
        "baseline_lp_fees_usd": aggregate_metrics.baseline_lp_fees,
        "defended_lp_fees_usd": aggregate_metrics.defended_lp_fees,
        "estimated_lp_welfare_gain": lp_welfare_gain,
    }

    rows_out: list[dict[str, object]] = []
    for variant in variants:
        metrics = scenario_metrics[variant.name]
        variant_detection = rate(metrics.true_positives, metrics.true_positives + metrics.false_negatives)
        variant_fpr = rate(metrics.false_positives, metrics.false_positives + metrics.true_negatives)
        variant_precision = rate(metrics.true_positives, metrics.true_positives + metrics.false_positives)
        variant_profit_cut = -pct_change(metrics.baseline_attacker_profit, metrics.defended_attacker_profit)
        variant_lp_gain = pct_change(metrics.baseline_lp_fees, metrics.defended_lp_fees)
        rows_out.append(
            {
                "variant": variant.name,
                "detection_rate": variant_detection,
                "false_positive_rate": variant_fpr,
                "precision": variant_precision,
                "attacker_profit_cut": variant_profit_cut,
                "lp_welfare_gain": variant_lp_gain,
                "flagged": metrics.flagged_by_hook,
            }
        )

    return summary, pd.DataFrame(rows_out)


def main() -> None:
    summary, variant_df = compute_ablation(DATASET)

    print("JIT Defense Simulation Summary")
    for key in (
        "dataset",
        "rows",
        "unique_pools",
        "unique_pairs",
        "unique_providers",
        "ground_truth_attacks",
        "flagged_by_hook",
    ):
        print(f"{key}: {summary[key]}")
    for key in (
        "detection_rate",
        "false_positive_rate",
        "precision",
        "estimated_attacker_profit_cut",
        "estimated_lp_welfare_gain",
    ):
        print(f"{key}: {summary[key]:.2%}")
    for key in (
        "baseline_attacker_profit_usd",
        "defended_attacker_profit_usd",
        "baseline_lp_fees_usd",
        "defended_lp_fees_usd",
    ):
        print(f"{key}: {summary[key]:,.2f}")
    print()
    print("Defense Variant Comparison")
    print("variant,detection_rate,false_positive_rate,precision,attacker_profit_cut,lp_welfare_gain,flagged")
    for _, row in variant_df.iterrows():
        print(
            f"{row['variant']},{row['detection_rate']:.2%},{row['false_positive_rate']:.2%},{row['precision']:.2%},"
            f"{row['attacker_profit_cut']:.2%},{row['lp_welfare_gain']:.2%},{int(row['flagged'])}"
        )


if __name__ == "__main__":
    main()
