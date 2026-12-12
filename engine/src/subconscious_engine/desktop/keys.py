"""Parsing of key combinations such as ``ctrl+shift+s`` into a canonical form.

Backends map the canonical names to their own key codes. Anything that is not a modifier or
a known named key must be a single character.
"""

from __future__ import annotations

from dataclasses import dataclass

from .models import INVALID, DesktopError

MODIFIERS = ("ctrl", "alt", "shift", "meta")
_ALIASES = {
    "control": "ctrl", "ctl": "ctrl", "option": "alt", "opt": "alt", "cmd": "meta",
    "command": "meta", "super": "meta", "win": "meta", "windows": "meta",
    "return": "enter", "esc": "escape", "del": "delete", "ins": "insert",
    "pgup": "pageup", "pgdn": "pagedown", "page_up": "pageup", "page_down": "pagedown",
    "spacebar": "space", "bksp": "backspace", "arrowup": "up", "arrowdown": "down",
    "arrowleft": "left", "arrowright": "right", "caps": "capslock", "prtsc": "printscreen",
}
NAMED = frozenset({
    "enter", "tab", "escape", "backspace", "delete", "insert", "home", "end", "pageup",
    "pagedown", "up", "down", "left", "right", "space", "capslock", "printscreen",
    *(f"f{number}" for number in range(1, 25)),
})
MAX_KEYS = 6


@dataclass(frozen=True, slots=True)
class KeyCombo:
    modifiers: tuple[str, ...]
    key: str  # a named key or a single character

    def __str__(self) -> str:
        return "+".join((*self.modifiers, self.key))


def parse_combo(text: str) -> KeyCombo:
    """``"Ctrl+Shift+S"`` becomes ``KeyCombo(("ctrl", "shift"), "s")``."""
    if not isinstance(text, str) or not text.strip():
        raise DesktopError(INVALID, "A key or key combination such as 'enter' or 'ctrl+s' is required.")
    raw = text.strip()
    if raw == "+":
        pieces = ["+"]
    elif raw.endswith("++"):  # "ctrl++" is ctrl and the plus key
        pieces = [piece.strip() for piece in raw[:-2].split("+")] + ["+"]
    else:
        pieces = [piece.strip() for piece in raw.split("+")]
    if len(pieces) > MAX_KEYS or any(not piece for piece in pieces):
        raise DesktopError(INVALID, f"'{text}' is not a valid key combination.")
    shifted = len(pieces) == 1 and len(pieces[0]) == 1 and pieces[0].isalpha() and pieces[0].isupper()
    names = [_ALIASES.get(piece.casefold(), piece.casefold() if len(piece) > 1 or piece.isalpha() else piece)
             for piece in pieces]
    modifiers = tuple(sorted({name for name in names[:-1]}, key=MODIFIERS.index)
                      if all(name in MODIFIERS for name in names[:-1]) else ())
    if names[:-1] and not modifiers:
        raise DesktopError(INVALID, f"'{text}': only ctrl, alt, shift and meta may precede the last key.")
    key = names[-1]
    if key in MODIFIERS and not modifiers:
        return KeyCombo((), key)  # a lone modifier press
    if key in MODIFIERS:
        raise DesktopError(INVALID, f"'{text}' must end with a non-modifier key.")
    if key not in NAMED and len(key) != 1:
        raise DesktopError(INVALID, f"'{key}' is not a recognised key name.")
    if shifted:  # a lone capital letter means shift+letter
        modifiers = ("shift",)
    return KeyCombo(modifiers, key)
