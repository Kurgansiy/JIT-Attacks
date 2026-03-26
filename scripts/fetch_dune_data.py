#!/usr/bin/env python3
from __future__ import annotations

import argparse
import csv
import os
import sys
import time
from pathlib import Path

import requests


API_BASE = "https://api.dune.com/api/v1"
DEFAULT_OUTPUT = Path("data/processed/jit_data.csv")
TERMINAL_STATES = {"QUERY_STATE_COMPLETED", "QUERY_STATE_FAILED", "QUERY_STATE_CANCELLED", "QUERY_STATE_EXPIRED"}


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Fetch historical JIT data from Dune")
    parser.add_argument("--query-id", type=int, required=True, help="Saved Dune query id")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT, help="CSV output path")
    parser.add_argument("--poll-interval", type=int, default=5, help="Seconds between status checks")
    parser.add_argument("--timeout", type=int, default=900, help="Maximum polling time in seconds")
    parser.add_argument(
        "--use-latest",
        action="store_true",
        help="Skip execution and fetch the latest available result for the query",
    )
    parser.add_argument(
        "--performance",
        choices=("medium", "large"),
        default="large",
        help="Dune execution performance tier",
    )
    return parser.parse_args()


def dune_headers(api_key: str) -> dict[str, str]:
    return {
        "X-Dune-API-Key": api_key,
        "Content-Type": "application/json",
    }


def ensure_success(response: requests.Response, context: str) -> None:
    if response.ok:
        return
    print(f"❌ {context}: HTTP {response.status_code}")
    print(response.text)
    sys.exit(1)


def execute_query(session: requests.Session, api_key: str, query_id: int, performance: str) -> str:
    response = session.post(
        f"{API_BASE}/query/{query_id}/execute",
        headers=dune_headers(api_key),
        json={"performance": performance},
        timeout=30,
    )
    ensure_success(response, "Не удалось запустить query")
    payload = response.json()
    execution_id = payload.get("execution_id")
    if not execution_id:
        print(f"❌ В ответе нет execution_id: {payload}")
        sys.exit(1)
    return execution_id


def poll_execution(session: requests.Session, api_key: str, execution_id: str, poll_interval: int, timeout: int) -> None:
    started = time.time()
    while True:
        response = session.get(
            f"{API_BASE}/execution/{execution_id}/status",
            headers=dune_headers(api_key),
            timeout=30,
        )
        ensure_success(response, "Не удалось получить execution status")
        payload = response.json()
        state = payload.get("state")
        print(f"⏳ execution {execution_id}: {state}")

        if state in TERMINAL_STATES:
            if state != "QUERY_STATE_COMPLETED":
                print(f"❌ Query завершился со статусом {state}")
                print(payload)
                sys.exit(1)
            return

        if time.time() - started > timeout:
            print(f"❌ Таймаут ожидания execution {execution_id}")
            sys.exit(1)

        time.sleep(poll_interval)


def fetch_latest_results(session: requests.Session, api_key: str, query_id: int) -> dict:
    response = session.get(
        f"{API_BASE}/query/{query_id}/results",
        headers=dune_headers(api_key),
        timeout=60,
    )
    ensure_success(response, "Не удалось получить latest query results")
    return response.json()


def fetch_execution_results(session: requests.Session, api_key: str, execution_id: str) -> dict:
    response = session.get(
        f"{API_BASE}/execution/{execution_id}/results",
        headers=dune_headers(api_key),
        timeout=60,
    )
    ensure_success(response, "Не удалось получить execution results")
    return response.json()


def write_csv(rows: list[dict], output_path: Path) -> None:
    if not rows:
        print("❌ Dune вернул пустой result set")
        sys.exit(1)

    output_path.parent.mkdir(parents=True, exist_ok=True)
    with output_path.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=rows[0].keys())
        writer.writeheader()
        writer.writerows(rows)


def main() -> None:
    args = parse_args()
    api_key = os.getenv("DUNE_API_KEY")
    if not api_key:
        print("❌ DUNE_API_KEY не установлен")
        sys.exit(1)

    session = requests.Session()
    print(f"📡 query_id={args.query_id}")

    if args.use_latest:
        payload = fetch_latest_results(session, api_key, args.query_id)
        execution_id = payload.get("execution_id", "latest")
    else:
        execution_id = execute_query(session, api_key, args.query_id, args.performance)
        poll_execution(session, api_key, execution_id, args.poll_interval, args.timeout)
        payload = fetch_execution_results(session, api_key, execution_id)

    result = payload.get("result", {})
    rows = result.get("rows", [])
    write_csv(rows, args.output)

    metadata = result.get("metadata", {})
    print(f"✅ execution_id={execution_id}")
    print(f"✅ rows={len(rows)}")
    if metadata:
        print(f"📊 total_row_count={metadata.get('total_row_count', metadata.get('row_count'))}")
        print(f"📦 result_set_bytes={metadata.get('result_set_bytes')}")
    print(f"💾 saved_to={args.output}")


if __name__ == "__main__":
    main()
