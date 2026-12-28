"""policy_texts.py: random policy.yaml texts after br's own types, with a wrong value or a damaged place here and there. For yaml_fuzz.py: text(maker, bits, tags)."""

import os

ODD = float(os.environ.get("ODD", 1))      # how often something is odd: 0.1 gives policies that are mostly right
# B bool, T text, N number, ("?", x) maybe, ("[", x) list, ("{", x) map, a dict: a struct, a list: one of these words, "G" a gate, "S" a status
LIMIT = {"soft": ("?", "N"), "hard": ("?", "N")}
GROUP = {"statuses": ("[", "S"), **LIMIT}
TOGGLE = {"enabled": "B"}
SHAPE = {
    "close_policy": {"require_close_reason": {"enabled": "B", "min_length": "N", "regex": ("?", "T")}, "require_acceptance_criteria_satisfied": TOGGLE, "forbid_self_close_after_in_progress": TOGGLE,
                     "forbid_close_with_deferred_dependents": TOGGLE, "attribution": {"tier": ["off", "capture"], "fields": ("[", "T")}, "require_typed_references": {"enabled": "B", "required_kinds": ("[", "T")}},
    "workflow": {"strict": "B", "statuses": ("[", "S"), "transitions": ("{", ("[", "S")), "class_transitions": ("[", {"issue_type": "T", "from": "S", "to": "S"}),
                 "entry_routes": ("[", {"label": "T", "to": "S"}), "gates": ("{", {"require_all": ("[", "G"), "require_if": ("[", {"label": ("?", "T"), "priority": ("[", "N"), "gate": "G"})}),
                 "required_fields": ("{", ("[", ["acceptance_criteria", "acceptance_criteria_present", "prerequisites_complete", "transition_comment"])), "status_groups": {"ready": ("[", "S")},
                 "capacity": {"counting": {"hierarchy": ["all", "leaf_work", "roots", "weighted"], "weights": {"default": ("?", "N"), "types": ("{", "N"), "issues": ("{", "N")}},
                              "statuses": ("{", LIMIT), "groups": ("{", GROUP),
                              "admission": ("[", {"name": "T", "transitions": {"from": ("[", "S"), "to": ("[", "S")}, "require_below": {"statuses": ("{", "N"), "groups": ("{", "N")}}),
                              "exemptions": {"providers": ("[", "T"), "require_expiry": "B", "max_ttl_seconds": ("?", "N")},
                              "scopes": ("{", {"statuses": ("{", LIMIT), "groups": ("{", GROUP)})}},
    "allow_bypass": "B",
}
WANTED = {"issue_type", "from", "to", "gate", "name", "require_below", "providers"}      # serde asks for most of these
OTHER = ["close_policy", "enabled", "regex", "tier", "strict", "statuses", "soft", "from", "label", "gate", "ready", "zz", "1", "~", "[a]"]
STATUS = ["open", "in_progress", "blocked", "closed", "review", "Open", " open ", "draft", "deferred", "*", "ready", "initial", "any", "tombstone", "q\u00e9", "in progress", "\u00a0open", "review\u3000", "Q\u00c9 ", "\u2003", "\u0130x", "\ufeffopen"]
NAMES = ["open", "in_progress", "review", "wip", "g1", "bug", "task", "open -> closed", "open->in_progress", "* -> closed", "a -> b -> c", "->", "repository", "subtree", "assignee", "harness", "session",
         "zz-x", "x", "", "\u00a0open\u2003->\u3000closed ", "open -> \u2028", "\u00a0", " review\u3000", "\u00c9t\u00e9 -> closed", "\u200bopen", "\tbug\u00a0", "initial -> open", "<initial> -> open"]
GATES = ["ci", "review", "security", "min_reviewers", "{min_reviewers: 2}", "{ min_reviewers: 1 }"]
ODD_GATES = ["{min_reviewers: -1}", "{min_reviewers: 4294967296}", '{min_reviewers: "2"}', "{min_reviewers: 2, label: a}", "{label: a}", "{zz: 1, b: 2}", "{}", "[]", "3", "true", "~", "[ci]", "{1: 2}",
             "{min_reviewers: 1, min_reviewers: 2}", "{a: {b: 1, b: 2}}", "{min_reviewers: 1.0}", "!x ci", "{min_reviewers: 99999999999999999999}", '""']
NUMBERS = ["0", "1", "2", "3", "5", "10", "20", "4294967295"]
ODD_NUMBERS = ["-1", "-0", "4294967296", "18446744073709551616", "1.0", "1e2", "0x10", "007", '"3"', "+4", "null", "2147483648", "-2147483649"]


class Policy:
    def __init__(self, maker, tags):
        self.r, self.maker, self.tags, self.anchors = maker.r, maker, tags, []

    def leaf(self, shape, inside):
        r = self.r
        if r.random() < 0.02 * ODD:
            return self.maker.scalar(inside)
        tag = r.choice(self.tags) + " " if r.random() < 0.01 * ODD else ""
        if shape == "B":
            w = r.choice(["true", "false"]) if r.random() < 1 - 0.04 * ODD else r.choice(["True", "FALSE", "yes", '"true"', "1"])
        elif shape == "N":
            w = r.choice(NUMBERS if r.random() < 1 - 0.04 * ODD else ODD_NUMBERS)
        elif shape == "G":
            w = r.choice(GATES if r.random() < 1 - 0.12 * ODD else ODD_GATES)
        elif isinstance(shape, list):
            w = r.choice(shape) if r.random() < 1 - 0.04 * ODD else r.choice(["none", "!" + shape[0], "!" + shape[0] + " x", "Off", "1", "[]", "{}", '"' + shape[-1] + '"', "!zz", "", "null"])
        elif shape == "S":
            w = r.choice(STATUS[: 5 if r.random() < 1 - 0.15 * ODD else 99])
        else:
            w = r.choice((NAMES[:19] if r.random() < 1 - 0.2 * ODD else NAMES) + ["note"] * 3 + ["false", "1"])
        if w[:1] in ("*", " ", "<", "") or w[-1:] == " " or (r.random() < 0.05 * ODD and w[0] not in "{[!\"'"):
            w = "'" + w + "'" if w or r.random() < 0.7 else w
        return tag + w

    def value(self, shape, indent, inside):
        """What stands behind `key:`: a text with its first blank or break, or without one for a flow."""
        r = self.r

        def small(w):
            return w if inside else " " + w + "\n"
        if self.anchors and r.random() < 0.02 * ODD:
            return small("*" + r.choice(self.anchors))
        if isinstance(shape, tuple) and shape[0] == "?":
            if r.random() < 0.08:
                return small(r.choice(["null", "~", "", '""', "!!null x", "!!null ~"]))
            shape = shape[1]
        if isinstance(shape, (str, list)):
            return small(self.leaf(shape, inside))
        if r.random() < 0.012 * ODD:           # something else altogether
            return small(r.choice(["", "[]", "{}", "~", "x", "3", "true", "[a]", "{a: b}", "!x {}", "!!map {}", "- "]))
        anchor = ""
        if r.random() < 0.04:
            self.anchors.append("s" + str(len(self.anchors)))
            anchor = "&" + self.anchors[-1] + " "
        flow = inside or r.random() < 0.15
        front, back = ("", "") if inside else (" ", "\n")
        if not isinstance(shape, dict) and shape[0] == "[":
            items = [shape[1]] * r.choice([0, 1, 1, 2, 3])
            if flow or not items:
                return front + anchor + "[" + ", ".join(self.value(s, 0, True) for s in items) + "]" + back
            out = " " + anchor.strip() + "\n" if anchor else "\n"
            for s in items:
                body = self.value(s, indent + 2, False)
                if body.startswith("\n" + " " * (indent + 2)) and r.random() < 0.9:
                    body = " " + body[indent + 3:]
                out += " " * indent + "-" + body
            return out
        if isinstance(shape, dict):
            keys = [k for k in shape if r.random() < (1 - 0.25 * ODD if k in WANTED else 0.75 if len(shape) < 4 else 0.35)]
            if r.random() < 0.05 * ODD:
                keys.append(r.choice(OTHER))
            if keys and r.random() < 0.01 * ODD:
                keys.append(keys[0])
            r.shuffle(keys)
            pairs = [(k, shape.get(k, "T")) for k in keys]
        else:
            names = [r.choice(NAMES[:19] if r.random() < 1 - 0.2 * ODD else NAMES) for _ in range(r.randint(0, 3))]
            if r.random() < 0.9:
                names = list(dict.fromkeys(names))
            pairs = [("'" + k + "'" if k[:1] in ("", "*", "<", "-") else k, shape[1]) for k in names]
        if flow or not pairs:
            return front + anchor + "{" + ", ".join(k + ": " + self.value(s, 0, True) for k, s in pairs) + "}" + back
        out = " " + anchor.strip() + "\n" if anchor else "\n"
        for k, s in pairs:
            out += " " * indent + k + ":" + self.value(s, indent + 2, False)
        return out


def text(maker, bits, tags):
    r = maker.r
    out = Policy(maker, tags).value(SHAPE, 0, False).lstrip("\n").lstrip(" ")
    if r.random() < 0.2 * ODD:
        at, way = r.randint(0, len(out)), r.random()
        out = out[:at] + (r.choice(bits) + out[at:] if way < 0.6 else out[at + r.randint(1, 4):] if way < 0.85 else " " + out[at:])
    return out
