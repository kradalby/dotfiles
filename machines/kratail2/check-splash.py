#!/usr/bin/env python3
"""Exercise Splash's Chat API and report per-request timings."""

import argparse
import json
import time
import urllib.error
import urllib.request
import uuid
from concurrent.futures import ThreadPoolExecutor
from typing import NotRequired, TypedDict, cast


class Function(TypedDict):
    name: str
    arguments: str


class ToolCall(TypedDict):
    type: str
    function: Function


class Message(TypedDict):
    content: NotRequired[str | None]
    tool_calls: NotRequired[list[ToolCall]]


class Choice(TypedDict):
    message: Message
    finish_reason: str | None


class Reply(TypedDict):
    choices: list[Choice]
    timings: dict[str, float]


class Event(TypedDict, total=False):
    choices: list[dict[str, Message]]
    timings: dict[str, float]
    error: dict[str, str]


CODING = """A Go HTTP handler starts a goroutine per item, writes results on an
unbuffered channel, and returns after the first error. During client
disconnects, goroutines stay blocked in runtime.chansend. Current code:

    func gather(ctx context.Context, ids []string) ([]Item, error) {
        results := make(chan result)
        for _, id := range ids {
            go func(id string) {
                item, err := fetch(ctx, id)
                results <- result{item, err}
            }(id)
        }
        var items []Item
        for range ids {
            r := <-results
            if r.err != nil {
                return nil, r.err
            }
            items = append(items, r.item)
        }
        return items, nil
    }

Review the trace below. Give a cancellation-safe Go patch and one regression
test. Assume fetch honors context cancellation. Keep result order and cap
in-flight work at eight. Explain how your fix handles an empty input.
"""
DECISION_FIELDS = ("verdict", "rule_ids", "explanation")
DECISION_SCHEMA = {
    "type": "object",
    "properties": {
        "verdict": {"enum": ["pass", "fail", "needs_review"]},
        "rule_ids": {"type": "array", "items": {"type": "string"}},
        "explanation": {"type": "string", "minLength": 1, "maxLength": 200},
    },
    "required": DECISION_FIELDS,
    "additionalProperties": False,
}


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base_url", help="Splash URL, with or without /v1")
    parser.add_argument("model", help="Declared model ID")
    parser.add_argument("--context", type=int, default=131072, help="Configured context in tokens")
    args = parser.parse_args()
    base_url = str(args.base_url).rstrip("/").removesuffix("/v1")
    model = str(args.model)
    context = int(args.context)
    if context < 1:
        parser.error("--context must be positive")

    def request(messages: list[dict[str, str]], **fields: object) -> urllib.request.Request:
        return urllib.request.Request(
            base_url + "/v1/chat/completions",
            data=json.dumps(
                {
                    "model": model,
                    "messages": messages,
                    "temperature": 0,
                    "enable_thinking": False,
                    "max_tokens": 512,
                    **fields,
                }
            ).encode(),
            headers={"Content-Type": "application/json"},
        )

    def ask(label: str, prompt: str, **fields: object) -> Choice:
        started = time.monotonic()
        with urllib.request.urlopen(
            request([{"role": "user", "content": prompt}], **fields), timeout=180
        ) as response:
            reply = cast(Reply, json.load(response))
        print(
            json.dumps(
                {
                    "check": label,
                    "elapsed_s": time.monotonic() - started,
                    **reply["timings"],
                }
            ),
            flush=True,
        )
        return reply["choices"][0]

    def stream(label: str, messages: list[dict[str, str]]) -> tuple[str, dict[str, float]]:
        started = time.monotonic()
        first_token = None
        content: list[str] = []
        timings: dict[str, float] = {}
        ended = False
        with urllib.request.urlopen(request(messages, stream=True), timeout=180) as response:
            for line in response:
                if not line.startswith(b"data:"):
                    continue
                data = line.removeprefix(b"data:").strip()
                if data == b"[DONE]":
                    ended = True
                    break
                chunk = cast(Event, json.loads(data))
                if "error" in chunk:
                    raise ValueError(f"{label}: {chunk['error']}")
                choices = chunk.get("choices", [])
                if choices and (piece := choices[0].get("delta", {}).get("content")):
                    if first_token is None:
                        first_token = time.monotonic()
                    content.append(piece)
                timings = chunk.get("timings", timings)
        if not ended or first_token is None or not timings or not "".join(content).strip():
            raise ValueError(f"{label}: incomplete or empty coding stream")
        print(
            json.dumps({"check": label, "ttft_s": first_token - started, **timings}),
            flush=True,
        )
        return "".join(content), timings

    trace = "\n".join(
        f"trace[{i:x}] request={i + 12345} stage=fetch workers=8 state=blocked" for i in range(120)
    )
    run = uuid.uuid4().hex
    messages = [{"role": "user", "content": f"Report {run}\n\n{CODING}\n{trace}"}]
    answer, timings = stream("coding", messages)
    require(timings.get("draft_n", 0) > 0, "coding: Splash reported no speculative draft tokens")
    _, follow_up = stream(
        "cached-follow-up",
        [
            *messages,
            {"role": "assistant", "content": answer},
            {"role": "user", "content": "Now show only the test for an empty list of IDs."},
        ],
    )
    require(follow_up.get("cache_n", 0) > 0, "follow-up: Splash reported no cache hit")

    started = time.monotonic()
    with ThreadPoolExecutor(max_workers=2) as pool:
        parallel = [
            pool.submit(
                stream,
                f"concurrent-{i}",
                [
                    {"role": "user", "content": f"Report {run}-{i}\n\n{CODING}\n{trace}"},
                ],
            )
            for i in (1, 2)
        ]
        for future in parallel:
            future.result()
    print(json.dumps({"check": "concurrent-pair", "elapsed_s": time.monotonic() - started}))

    choice = ask(
        "structured",
        "Rule LOG-1: use structured logging, never print debugging output. "
        'Commit adds fmt.Println("debug") to a request handler. '
        "Evaluate it. Return verdict, relevant rule_ids and a short explanation.",
        max_tokens=128,
        response_format={
            "type": "json_schema",
            "json_schema": {"name": "commit_decision", "strict": True, "schema": DECISION_SCHEMA},
        },
    )
    raw: object = json.loads(choice["message"].get("content") or "null")
    if not isinstance(raw, dict):
        raise ValueError(f"structured: expected an object, got {raw!r}")
    body = cast(dict[str, object], raw)
    explanation = body.get("explanation")
    require(
        choice["finish_reason"] == "stop"
        and set(body) == set(DECISION_FIELDS)
        and body["verdict"] == "fail"
        and body["rule_ids"] == ["LOG-1"]
        and isinstance(explanation, str)
        and len(explanation) <= 200
        and bool(explanation.strip()),
        f"structured: invalid decision {body!r}",
    )
    print(json.dumps(body), flush=True)

    tool = {
        "name": "read_file",
        "description": "Read the source at the given path",
        "strict": True,
        "parameters": {
            "type": "object",
            "properties": {"path": {"type": "string"}},
            "required": ["path"],
            "additionalProperties": False,
        },
    }
    choice = ask(
        "tool",
        "Use read_file to inspect cmd/worker/main.go before editing it.",
        tools=[{"type": "function", "function": tool}],
        tool_choice={"type": "function", "function": {"name": "read_file"}},
        parallel_tool_calls=False,
        max_tokens=128,
    )
    calls = choice["message"].get("tool_calls", [])
    require(
        choice["finish_reason"] == "tool_calls"
        and len(calls) == 1
        and calls[0]["type"] == "function"
        and calls[0]["function"]["name"] == "read_file"
        and json.loads(calls[0]["function"]["arguments"]) == {"path": "cmd/worker/main.go"},
        f"tool: invalid call {calls!r}",
    )

    # Separate space-prefixed words guarantee enough tokens for the Qwen tokenizer.
    oversized = request([{"role": "user", "content": " x" * (2 * context)}], max_tokens=1)
    try:
        with urllib.request.urlopen(oversized, timeout=180):
            raise ValueError("oversized: server accepted input above the configured context")
    except urllib.error.HTTPError as error:
        with error:
            detail = cast(Event, json.load(error)).get("error", {})
        if error.code != 400 or detail.get("code") != "context_length_exceeded":
            raise ValueError(f"oversized: HTTP {error.code} {detail}") from error
        print(json.dumps({"check": "oversized", "http_status": error.code, **detail}))


if __name__ == "__main__":
    try:
        main()
    except urllib.error.HTTPError as error:
        with error:
            raise SystemExit(
                f"HTTP {error.code}: {error.read().decode(errors='replace')}"
            ) from error
    except (OSError, ValueError, KeyError) as error:
        raise SystemExit(str(error)) from error
