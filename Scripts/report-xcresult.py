#!/usr/bin/env python3
"""Print per-test timings and exact failure messages from an .xcresult bundle."""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path


def run_xcresulttool(subcommand: str, bundle_path: Path) -> dict:
    proc = subprocess.run(
        [
            "xcrun",
            "xcresulttool",
            "get",
            "test-results",
            subcommand,
            "--path",
            str(bundle_path),
            "--compact",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(
            f"xcresulttool {subcommand} failed ({proc.returncode}): {proc.stderr.strip()}"
        )
    return json.loads(proc.stdout)


def collect_test_cases(nodes: list[dict], suite_prefix: list[str] | None = None) -> list[dict]:
    suite_prefix = suite_prefix or []
    cases: list[dict] = []
    for node in nodes:
        node_type = node.get("nodeType")
        name = node.get("name", "")
        children = node.get("children") or []
        if node_type == "Test Case":
            ident = node.get("nodeIdentifier") or "/".join(suite_prefix + [name])
            duration = node.get("durationInSeconds")
            cases.append(
                {
                    "id": ident,
                    "name": name,
                    "result": node.get("result", "Unknown"),
                    "duration": float(duration) if duration is not None else 0.0,
                }
            )
            continue
        next_prefix = suite_prefix
        if node_type in ("Test Suite", "Unit test bundle", "UI test bundle") and name:
            next_prefix = suite_prefix + [name]
        if children:
            cases.extend(collect_test_cases(children, next_prefix))
    return cases


def format_report(summary: dict, tests_payload: dict, label: str = "Tests", top_n: int = 12) -> tuple[str, str]:
    total = summary.get("totalTestCount", 0)
    passed = summary.get("passedTests", 0)
    failed = summary.get("failedTests", 0)
    skipped = summary.get("skippedTests", 0)
    result = summary.get("result", "Unknown")
    start = summary.get("startTime")
    finish = summary.get("finishTime")
    elapsed = (finish - start) if (isinstance(start, (int, float)) and isinstance(finish, (int, float))) else None

    elapsed_str = f" in {elapsed:.1f}s" if elapsed is not None else ""
    headline = f"{label}: {result} ({passed}/{total} passed, {failed} failed, {skipped} skipped{elapsed_str})"

    cases = collect_test_cases(tests_payload.get("testNodes") or [])
    slowest = sorted(cases, key=lambda c: c["duration"], reverse=True)[:top_n]
    failures = summary.get("testFailures") or []

    lines = [headline]
    if failures:
        lines.append("Failures:")
        for item in failures:
            target = item.get("targetName", "")
            ident = item.get("testIdentifierString") or item.get("testName", "unknown")
            text = (item.get("failureText") or "").strip()
            prefix = f"{target}/" if target and not ident.startswith(target) else ""
            lines.append(f"  - {prefix}{ident}: {text}")

    if slowest:
        lines.append(f"Slowest {len(slowest)} test(s):")
        for case in slowest:
            lines.append(f"  - {case['duration']:6.2f}s [{case['result']}] {case['id']}")

    md_lines = [f"### {headline}"]
    if failures:
        md_lines.append("")
        md_lines.append("**Failures:**")
        for item in failures:
            ident = item.get("testIdentifierString") or item.get("testName", "unknown")
            text = (item.get("failureText") or "").strip().replace("\n", " ")
            md_lines.append(f"- `{ident}`: {text}")
    if slowest:
        md_lines.append("")
        md_lines.append("| Duration | Result | Test |")
        md_lines.append("| ---: | --- | --- |")
        for case in slowest:
            md_lines.append(f"| {case['duration']:.2f}s | {case['result']} | `{case['id']}` |")
    md_lines.append("")

    return "\n".join(lines), "\n".join(md_lines)


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        sys.stderr.write("Usage: report-xcresult.py <path.xcresult> [label]\n")
        return 2
    bundle_path = Path(argv[1])
    label = argv[2] if len(argv) > 2 else "Tests"
    if not bundle_path.exists():
        sys.stderr.write(f"No xcresult bundle found at {bundle_path}\n")
        return 0
    try:
        summary = run_xcresulttool("summary", bundle_path)
        tests_payload = run_xcresulttool("tests", bundle_path)
        console_text, markdown_text = format_report(summary, tests_payload, label=label)
        print(console_text)
        summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
        if summary_path:
            with open(summary_path, "a", encoding="utf-8") as handle:
                handle.write(markdown_text + "\n")
    except Exception as exc:  # pylint: disable=broad-except
        sys.stderr.write(f"Warning: could not summarize {bundle_path}: {exc}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
