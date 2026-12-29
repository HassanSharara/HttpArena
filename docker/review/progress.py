#!/usr/bin/env python3
"""Shows in the log what the agent is doing, and keeps its answer. Usage: agent | progress.py <result file>

Reads Claude Code's stream-json, one event per line. The last one, of type "result", is the answer.

What it prints was influenced by the pull request, and the runner takes some lines of a log as commands
("::error::", "##[...]"). So everything stays on one line behind a time, and run.sh has the runner
ignore commands meanwhile.
"""

import json
import sys
import time

# the argument that says what a tool call is about
ABOUT = ("command", "file_path", "pattern", "url", "id", "name", "query")
LIMIT = 300


def line(text) -> str:
    text = " ".join("".join(c if c.isprintable() else " " for c in str(text)).split())
    text = text.replace("##[", "## [")
    return text[:LIMIT] + "…" if len(text) > LIMIT else text


def describe(event: dict) -> list[str]:
    """The lines an event is worth, most often none."""
    if event.get("type") == "result":
        return [f"Done after {event.get('num_turns', '?')} turns: {event.get('subtype', '')}"]
    if event.get("type") == "system" and event.get("subtype") == "init":
        servers = ", ".join(f"{s.get('name')} {s.get('status')}" for s in event.get("mcp_servers") or [])
        return [line(f"Started with {event.get('model')} ({servers})")]
    if event.get("type") == "system" and event.get("subtype") == "api_retry":
        return [line(f"The model does not answer ({event.get('error_status')} {event.get('error')}), "
                     f"attempt {event.get('attempt')} of {event.get('max_retries')}")]
    found = []
    content = (event.get("message") or {}).get("content")
    for part in content if isinstance(content, list) else []:
        kind = part.get("type")
        if event.get("type") == "assistant" and kind == "text" and part.get("text", "").strip():
            found.append(line(part["text"]))
        elif event.get("type") == "assistant" and kind == "tool_use":
            name = part["name"].removeprefix("mcp__http-arena__")
            if name == "StructuredOutput":
                found.append("→ Writing the review")
                continue
            given = part.get("input") or {}
            about = next((given[key] for key in ABOUT if given.get(key)), "")
            found.append(line(f"→ {name} {about}"))
        elif event.get("type") == "user" and kind == "tool_result" and part.get("is_error"):
            found.append(line(f"  failed: {part.get('content')}"))
    return found


def main(result: str) -> None:
    start = time.monotonic()
    for raw in sys.stdin.buffer:
        text = raw.decode("utf-8", "replace")
        # nothing in the log is worth losing a review for
        try:
            event = json.loads(text)
            if event.get("type") == "result":
                with open(result, "w", encoding="utf-8") as out:
                    out.write(text)
            lines = describe(event)
        except (ValueError, AttributeError, KeyError, TypeError):
            lines = [line(text)]
        minutes, seconds = divmod(int(time.monotonic() - start), 60)
        for shown in lines:
            sys.stdout.buffer.write(f"[{minutes:02}:{seconds:02}] {shown}\n".encode())
        sys.stdout.buffer.flush()


if __name__ == "__main__":
    main(sys.argv[1])
