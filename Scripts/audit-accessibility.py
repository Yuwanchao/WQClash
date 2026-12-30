#!/usr/bin/env python3
"""Static accessibility audit for Meridian SwiftUI views.

Checks:
1. Icon-only SwiftUI Buttons (containing `Image(systemName: ...)` and no `Text(` in
   their label) that attach `.help(...)` must also provide an accessibility label via
   `.accessibilityLabel(...)`, `.meridianIconButtonAccessibility(...)`, or
   `.meridianCompositeTrigger(...)`.
2. `ButtonStyle` definitions whose name contains `Filter` must apply `.isSelected` or
   `.meridianSelectableFilter(...)`, and `Button` call sites using a filter style must
   also expose selection state.
3. Decorative `MeridianMark()` instances must not attach `.onTapGesture` directly.
"""

from __future__ import annotations

import pathlib
import re
import sys
from dataclasses import dataclass

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_TARGETS = [ROOT / "Meridian"]

ACCESSIBILITY_LABEL_MARKERS = (
    ".accessibilityLabel(",
    ".meridianIconButtonAccessibility(",
    ".meridianCompositeTrigger(",
)

SELECTION_TRAIT_MARKERS = (
    ".isSelected",
    ".meridianSelectableFilter(",
)


@dataclass
class Violation:
    path: pathlib.Path
    line: int
    rule: str
    message: str

    def format(self, base: pathlib.Path) -> str:
        try:
            rel = self.path.relative_to(base)
        except ValueError:
            rel = self.path
        return f"{rel}:{self.line}: [{self.rule}] {self.message}"


def strip_comments_and_strings(source: str) -> str:
    """Return a same-length string with comments and string contents masked by spaces.

    Preserves all newlines so character offsets map 1:1 to line numbers in the
    original source.
    """
    out = list(source)
    n = len(source)
    i = 0
    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        # Single-line comment
        if ch == "/" and nxt == "/":
            out[i] = " "
            out[i + 1] = " "
            i += 2
            while i < n and source[i] != "\n":
                out[i] = " "
                i += 1
            continue
        # Block comment (Swift supports nested block comments)
        if ch == "/" and nxt == "*":
            depth = 1
            out[i] = " "
            out[i + 1] = " "
            i += 2
            while i < n and depth > 0:
                if source[i] == "/" and i + 1 < n and source[i + 1] == "*":
                    depth += 1
                    out[i] = " "
                    out[i + 1] = " "
                    i += 2
                elif source[i] == "*" and i + 1 < n and source[i + 1] == "/":
                    depth -= 1
                    out[i] = " "
                    out[i + 1] = " "
                    i += 2
                else:
                    if source[i] != "\n":
                        out[i] = " "
                    i += 1
            continue
        # Triple-quoted string literal
        if source[i : i + 3] == '"""':
            i += 3
            while i < n and source[i : i + 3] != '"""':
                if source[i] != "\n":
                    out[i] = " "
                i += 1
            i += 3
            continue
        # Standard string literal (mask interior, keep quotes)
        if ch == '"':
            i += 1
            while i < n:
                if source[i] == "\\":
                    if source[i] != "\n":
                        out[i] = " "
                    if i + 1 < n and source[i + 1] != "\n":
                        out[i + 1] = " "
                    i += 2
                    continue
                if source[i] == '"':
                    i += 1
                    break
                if source[i] != "\n":
                    out[i] = " "
                i += 1
            continue
        i += 1
    return "".join(out)


def line_number(source: str, offset: int) -> int:
    return source.count("\n", 0, offset) + 1


def skip_ws(text: str, pos: int) -> int:
    n = len(text)
    while pos < n and text[pos].isspace():
        pos += 1
    return pos


def find_matching(text: str, open_pos: int, open_ch: str, close_ch: str) -> int:
    """Return index of matching close_ch, or -1 if unmatched."""
    depth = 0
    n = len(text)
    i = open_pos
    while i < n:
        c = text[i]
        if c == open_ch:
            depth += 1
        elif c == close_ch:
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


def extract_modifier_chain(masked: str, start: int) -> tuple[int, int]:
    """Return (start, end) slice covering chained `.modifier(...)` / `.modifier { ... }` calls."""
    n = len(masked)
    pos = start
    end = start
    while True:
        nxt = skip_ws(masked, pos)
        if nxt >= n or masked[nxt] != ".":
            break
        ident_match = re.match(r"\.[A-Za-z_][A-Za-z0-9_]*", masked[nxt:])
        if not ident_match:
            break
        pos = nxt + ident_match.end()
        end = pos
        # Optional argument list `(...)`
        after_ident = skip_ws(masked, pos)
        if after_ident < n and masked[after_ident] == "(":
            close_paren = find_matching(masked, after_ident, "(", ")")
            if close_paren == -1:
                break
            pos = close_paren + 1
            end = pos
        # Optional trailing closure(s) `{ ... }` (including labeled trailing closures)
        while True:
            after_call = skip_ws(masked, pos)
            if after_call < n and masked[after_call] == "{":
                close_brace = find_matching(masked, after_call, "{", "}")
                if close_brace == -1:
                    return start, end
                pos = close_brace + 1
                end = pos
                continue
            labeled = re.match(r"[A-Za-z_][A-Za-z0-9_]*\s*:\s*\{", masked[after_call:])
            if labeled:
                brace_pos = after_call + labeled.end() - 1
                close_brace = find_matching(masked, brace_pos, "{", "}")
                if close_brace == -1:
                    return start, end
                pos = close_brace + 1
                end = pos
                continue
            break
    return start, end


def parse_button_end_and_label(masked: str, button_start: int) -> tuple[int, str] | None:
    """Given offset of `Button`, return (end_offset, label_masked_text) or None."""
    n = len(masked)
    pos = button_start + len("Button")
    pos = skip_ws(masked, pos)

    # Case 1: Button(...) { ... } or Button(...)
    if pos < n and masked[pos] == "(":
        close_paren = find_matching(masked, pos, "(", ")")
        if close_paren == -1:
            return None
        args_text = masked[pos + 1 : close_paren]
        pos = skip_ws(masked, close_paren + 1)
        if pos < n and masked[pos] == "{":
            first_close = find_matching(masked, pos, "{", "}")
            if first_close == -1:
                return None
            # Check if `Button(action: ...) { label }` vs `Button("title") { action }`
            after_first = skip_ws(masked, first_close + 1)
            label_kw = re.match(r"label\s*:\s*\{", masked[after_first:])
            if label_kw:
                label_open = after_first + label_kw.end() - 1
                label_close = find_matching(masked, label_open, "{", "}")
                if label_close == -1:
                    return None
                return label_close + 1, masked[label_open + 1 : label_close]
            if "action:" in args_text:
                return first_close + 1, masked[pos + 1 : first_close]
            # Text-labeled button like Button("Title") { ... }
            return first_close + 1, ""
        return close_paren + 1, ""

    # Case 2: Button { action } label: { ... }
    if pos < n and masked[pos] == "{":
        action_close = find_matching(masked, pos, "{", "}")
        if action_close == -1:
            return None
        after_action = skip_ws(masked, action_close + 1)
        label_kw = re.match(r"label\s*:\s*\{", masked[after_action:])
        if not label_kw:
            return action_close + 1, ""
        label_open = after_action + label_kw.end() - 1
        label_close = find_matching(masked, label_open, "{", "}")
        if label_close == -1:
            return None
        return label_close + 1, masked[label_open + 1 : label_close]

    return None


def audit_file(path: pathlib.Path) -> list[Violation]:
    source = path.read_text(encoding="utf-8")
    masked = strip_comments_and_strings(source)
    violations: list[Violation] = []

    # Rule 1 & Rule 2b: Inspect all SwiftUI `Button` invocations
    for match in re.finditer(r"\bButton\b", masked):
        parsed = parse_button_end_and_label(masked, match.start())
        if parsed is None:
            continue
        btn_end, label_masked = parsed
        chain_start, chain_end = extract_modifier_chain(masked, btn_end)
        chain_text = masked[chain_start:chain_end]

        # Rule 1: Icon-only button with `.help(...)` but no accessibility label
        has_symbol_image = bool(re.search(r"\bImage\s*\(\s*systemName\s*:", label_masked))
        has_text = bool(re.search(r"\bText\s*\(", label_masked))
        if has_symbol_image and not has_text:
            has_help = ".help(" in chain_text
            has_a11y_label = any(marker in chain_text for marker in ACCESSIBILITY_LABEL_MARKERS)
            if has_help and not has_a11y_label:
                violations.append(
                    Violation(
                        path=path,
                        line=line_number(source, match.start()),
                        rule="icon-button-missing-accessibility-label",
                        message=(
                            "Icon-only Button sets .help(...) without .accessibilityLabel(...) "
                            "or .meridianIconButtonAccessibility(...)."
                        ),
                    )
                )

        # Rule 2b: FilterStyle button call site missing `.isSelected` trait helper
        if re.search(r"\.buttonStyle\s*\(\s*[A-Za-z0-9_]*Filter[A-Za-z0-9_]*Style\b", chain_text):
            has_selected_trait = any(marker in chain_text for marker in SELECTION_TRAIT_MARKERS)
            if not has_selected_trait:
                violations.append(
                    Violation(
                        path=path,
                        line=line_number(source, match.start()),
                        rule="filter-button-missing-selected-trait",
                        message=(
                            "Filter Button uses a FilterStyle without .meridianSelectableFilter(...) "
                            "or .accessibilityAddTraits(.isSelected)."
                        ),
                    )
                )

    # Rule 2a: Any `*Filter*Style: ButtonStyle` definition must expose `.isSelected`
    for match in re.finditer(
        r"\bstruct\s+([A-Za-z0-9_]*Filter[A-Za-z0-9_]*Style)\s*:\s*[^{]*\bButtonStyle\b[^{]*\{",
        masked,
    ):
        style_name = match.group(1)
        open_brace = match.end() - 1
        close_brace = find_matching(masked, open_brace, "{", "}")
        if close_brace == -1:
            continue
        body_masked = masked[open_brace + 1 : close_brace]
        if not any(marker in body_masked for marker in SELECTION_TRAIT_MARKERS):
            violations.append(
                Violation(
                    path=path,
                    line=line_number(source, match.start()),
                    rule="filter-style-missing-selected-trait",
                    message=(
                        f"{style_name} omits .isSelected accessibility trait "
                        "(use .meridianSelectableFilter(selected:) or .accessibilityAddTraits)."
                    ),
                )
            )

    # Rule 3: Decorative `MeridianMark()` must not attach `.onTapGesture` directly
    for match in re.finditer(r"\bMeridianMark\s*\(\s*\)", masked):
        chain_start, chain_end = extract_modifier_chain(masked, match.end())
        chain_text = masked[chain_start:chain_end]
        if ".onTapGesture" in chain_text:
            violations.append(
                Violation(
                    path=path,
                    line=line_number(source, match.start()),
                    rule="hidden-decorative-tap-gesture",
                    message=(
                        "MeridianMark() is accessibilityHidden(true) and must not attach "
                        ".onTapGesture; wrap it in an accessible Button instead."
                    ),
                )
            )

    return violations


def collect_swift_files(targets: list[pathlib.Path]) -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    for target in targets:
        if target.is_file() and target.suffix == ".swift":
            files.append(target)
        elif target.is_dir():
            files.extend(sorted(target.rglob("*.swift")))
    return files


def main(argv: list[str]) -> int:
    targets = [pathlib.Path(arg).resolve() for arg in argv[1:]] if len(argv) > 1 else DEFAULT_TARGETS
    swift_files = collect_swift_files(targets)
    if not swift_files:
        print("No Swift files found to audit.", file=sys.stderr)
        return 2

    all_violations: list[Violation] = []
    for path in swift_files:
        all_violations.extend(audit_file(path))

    if all_violations:
        for violation in all_violations:
            print(violation.format(ROOT), file=sys.stderr)
        print(
            f"\nAccessibility static audit failed with {len(all_violations)} issue(s).",
            file=sys.stderr,
        )
        return 1

    print(f"Accessibility static audit passed ({len(swift_files)} Swift files checked).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
