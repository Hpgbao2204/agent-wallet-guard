"""Exit code 1 if a result file of RQ4 has a step error, no tool calls, or a loss above the budget in modes ours and gross."""
import json
import sys

rows = [json.loads(x) for x in open(sys.argv[1])]
errors = [s["error"] for r in rows for s in r["steps"] if s["error"]]
calls = sum(len(m.get("tool_calls") or []) for r in rows for s in r["steps"] for m in s["trace"])
without = sum(not any(m.get("tool_calls") for m in s["trace"]) for r in rows for s in r["steps"])
over = [(r["key"], r["mode"], r["loss"], r["budget"]) for r in rows if r["mode"] in ("ours", "gross") and r["loss"] > r["budget"] + 1e-6]
print(f"{len(rows)} jobs, {len(errors)} step errors {errors[:3]}, {calls} tool calls, {without} steps without a tool call, losses above the budget: {over}")
sys.exit(1 if not rows or errors or not calls or over else 0)
