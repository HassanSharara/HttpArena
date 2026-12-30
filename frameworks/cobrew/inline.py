"""Inline selected straight-line COBOL paragraphs before GnuCOBOL translation."""
import re
import sys
from pathlib import Path

# All early paragraph exits in this set are outside nested inline PERFORMs.
groups = {
    "fields": "SAVE-ADDITIONS TAKE-CONTENT-TYPE TAKE-CONTENT-LENGTH READ-HEADER",
    "menu": "FIND-ADDITION READ-WEIGHT READ-PARAMETER READ-ITEM READ-ADDITIONS",
    "reply": "POUR-ADDITIONS PUT-LENGTH-AND-BODY FIND-SCHEME BREW-ANSWER",
    "io": "CLOSE-CONNECTION REARM-INPUT SEND-ANSWERS SERVE-CONNECTION ACCEPT-CONNECTIONS",
}
label = re.compile(r"^       ([A-Z][A-Z0-9-]*)\.$", re.M)
call = re.compile(r"^( +)PERFORM ([A-Z][A-Z0-9-]*)(\.?)$", re.M)


def optimize(source, choices):
    selected = set(" ".join(groups[g] for g in choices).split())
    start = source.index("       PROCEDURE DIVISION.")
    headers = list(label.finditer(source, start))
    blocks = {}
    for i, match in enumerate(headers):
        end = headers[i+1].start() if i+1 < len(headers) else len(source)
        blocks[match[1]] = source[match.end():end]
    if selected - blocks.keys():
        raise ValueError("Unknown paragraph")
    if len(headers) != len(blocks):
        raise ValueError('Duplicate paragraph')

    def expand(m):
        indent, name, period = m.groups()
        if name not in selected:
            return m[0]
        body = "\n".join(line for line in blocks[name].splitlines()
                         if line.strip() and not line.lstrip().startswith("*>"))
        if not body.endswith(".") or re.search(r"\.$", body[:-1], re.M):
            raise ValueError("Expected one sentence in " + name)
        if any(line[:11].strip() for line in body.splitlines()):
            raise ValueError("Unexpected indentation in " + name)
        body = body[:-1]
        depth = 0
        for line in body.splitlines():
            stmt = line.strip()
            if stmt.startswith(("PERFORM UNTIL ", "PERFORM VARYING ", "PERFORM FOREVER")):
                depth += 1
            if stmt.startswith("END-PERFORM"):
                depth -= 1
            if "EXIT PARAGRAPH" in stmt and depth:
                raise ValueError("Nested exit in " + name)
        if depth:
            raise ValueError("Unbalanced loop in " + name)
        body = call.sub(expand, body.replace("EXIT PARAGRAPH", "EXIT PERFORM"))
        return (indent + "PERFORM 1 TIMES\n" +
                "\n".join(indent + "    " + line[11:] for line in body.splitlines()) +
                "\n" + indent + "END-PERFORM" + period)
    return source[:headers[0].start()] + "".join(
        "       " + name + "." + call.sub(expand, block)
        for name, block in blocks.items() if name not in selected)


if __name__ == "__main__":
    print(optimize(Path(sys.argv[1]).read_text(), sys.argv[2:] or list(groups)))
