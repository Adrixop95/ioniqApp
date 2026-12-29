#!/usr/bin/env python3
"""Refuse JavaScript that the car's Qt 5.4 (ES5) cannot read: one such line and the whole app does not load."""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
# Comments, strings and regular expressions: their contents are not code
SKIP = re.compile(
    r"""//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'"""
    r"""|(?<=[=(,:!&|?])(\s*)/(?![/*])(?:\\.|\[(?:\\.|[^\]\\\n])*\]|[^/\\\n\[])+/[gimuy]*""", re.S)
ES6 = [
    (r"\b(?:let|const)\s+[\w$\[{]", "let / const"),
    (r"=>", "arrow function"),
    (r"`", "template string"),
    (r"\bclass\s+\w+\s*(?:extends\b|\{)", "class"),
    (r"\bfor\s*\([^;)]*\bof\b", "for ... of"),
    (r"\.\.\.", "spread / rest"),
    (r"\?\.(?!\d)|\?\?", "?. / ??"),
    (r"\b(?:async|await)\s+\w", "async / await"),
    (r"\.(?:includes|startsWith|endsWith|padStart|padEnd|repeat)\(", "ES6 string or array method"),
    (r"\b(?:Object\.(?:assign|values|entries)|Array\.from|new (?:Promise|Map|Set))\b", "ES6 library"),
]


def blank(match):
    return re.sub(r"[^\n]", " ", match.group(0))


def check_duplicate_qml_props(path: pathlib.Path, code: str) -> int:
    """Catch duplicate QML property bindings ('Property value set multiple times') before qmlscene."""
    errs = 0
    # Stack entries: ('qml', set_of_props) or ('js', None)
    stack = []
    pending_kind = "qml"
    prop_re = re.compile(r"^([a-zA-Z_][a-zA-Z0-9_.]*)\s*:(?!=)")
    qml_obj_re = re.compile(r"(?:^|[;{}])\s*(?:[a-zA-Z_]\w*\s*:\s*)?[A-Z]\w*(?:\.[A-Z]\w*)*\s*$")
    for lineno, raw_line in enumerate(code.splitlines(), 1):
        for tok in re.split(r"([{};])", raw_line):
            t = tok.strip()
            if not t:
                continue
            if t == "{":
                stack.append((pending_kind, set() if pending_kind == "qml" else None))
                pending_kind = "js"
            elif t == "}":
                if stack:
                    stack.pop()
                pending_kind = "qml" if (not stack or stack[-1][0] == "qml") else "js"
            elif t == ";":
                if not stack or stack[-1][0] == "qml":
                    pending_kind = "qml"
            else:
                in_qml = bool(stack and stack[-1][0] == "qml")
                if not stack or in_qml:
                    if qml_obj_re.search(t):
                        pending_kind = "qml"
                    else:
                        pending_kind = "js"
                if in_qml and "?" not in t and not t.startswith(("property ", "signal ", "function ", "readonly ")):
                    m = prop_re.match(t)
                    if m:
                        prop = m.group(1)
                        seen = stack[-1][1]
                        if prop in seen:
                            print(f"{path.relative_to(ROOT)}:{lineno}: duplicate QML property '{prop}'")
                            errs += 1
                        seen.add(prop)
    return errs


errors = 0
files = sorted([*ROOT.glob("ui/*.qml"), *ROOT.glob("ui/*.js")])
for path in files:
    code = SKIP.sub(blank, path.read_text(encoding="utf-8"))
    for pattern, name in ES6:
        for match in re.finditer(pattern, code):
            line = code.count("\n", 0, match.start()) + 1
            print(f"{path.relative_to(ROOT)}:{line}: {name} is not ES5")
            errors += 1
    if path.suffix == ".qml":
        errors += check_duplicate_qml_props(path, code)
if errors:
    sys.exit(1)
print(f"qml: {len(files)} files are ES5 and duplicate-property clean")
