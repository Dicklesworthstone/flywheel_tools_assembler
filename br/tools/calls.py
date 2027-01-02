#!/usr/bin/env python3
"""calls.py [--all] MODULE.arm..: finds registers that a call destroys while they are still needed, saved registers that a function changes, and
addresses in memory that the system can't change when it loads the program.

It reads what build.sh leaves for the translator: out/linux-x64/obj/*.arm, arm64 code without macros. Such a mistake can work for months:
the callee just doesn't use the register yet, or uses it on x86-64 only, where x9 is r10. The first one was a count in x9 across sys_close.

  live    x1..x17 or v0..v31 is read behind a call of another module's function, which may change all of them, but for v8..v15.
          With --all also behind a function of the same module that changes it: often that is a second answer, given on purpose.
  saved   a global function changes x19..x28 without storing them to its frame and loading them again.
  address `.quad NAME` stands in TEXT or RODATA and not in RELRO. ELF programs at a fixed place link and run with it; for macOS it doesn't link.
exit: 0 nothing found, 1 something, 2 a line that this doesn't know
"""
import pathlib, re, sys

SAVED = {f"x{i}" for i in range(19, 29)}
LOOSE = {f"x{i}" for i in range(0, 18)} | {f"v{i}" for i in range(32) if not 8 <= i < 16}
REG = re.compile(r"\b([wx])(\d+)\b|\b([vqdshb])(\d+)\b")
NO_ANSWER = set("cmp cmn tst ccmp ccmn fcmp fcmpe cbz cbnz tbz tbnz str strb strh stur sturb sturh stp stnp st1 st2 st3 st4 prfm br svc nop dmb dsb isb hint brk yield".split())
ALSO_READ = set("movk bfi bfxil bfm ins bit bif bsl tbx mla mls umlal umlal2 smlal uadalp sadalp xtn2 sqxtn2 uqxtn2 shrn2 rshrn2 sli sri usra ssra aese aesd "
                "sha256h sha256h2 sha256su0 sha256su1 fmla fmls sha1su1 udot sdot".split())
PAIRS = {"ldp", "ldnp", "ldpsw", "ldaxp", "ldxp"}


def registers(text):
    found = []
    for m in REG.finditer(text):
        name = ("x" + m[2]) if m[1] else ("v" + m[4])
        if name != "x31":
            found.append(name)
    return found


def split(text):
    """the operands: a comma inside of [ ] or { } separates nothing"""
    parts, depth, now = [], 0, ""
    for c in text:
        if c in "[{":
            depth += 1
        elif c in "]}":
            depth -= 1
        if c == "," and depth == 0:
            parts.append(now.strip()); now = ""
        else:
            now += c
    if now.strip():
        parts.append(now.strip())
    return parts


def effect(op, text):
    """the registers that an instruction reads and writes"""
    parts = split(text)
    if op in NO_ANSWER or op.startswith("b."):
        read, wrote = set(registers(text)), set()
    elif op in ("ld1", "ld2", "ld3", "ld4", "ld1r"):
        wrote = set(registers(parts[0])); read = set(registers(" ".join(parts[1:])))
        if "[" in parts[0].split("}")[-1]:
            read |= wrote
    else:
        count = 2 if op in PAIRS else 1
        wrote = set(registers(" ".join(parts[:count]))); read = set(registers(" ".join(parts[count:])))
        if op in ALSO_READ or re.search(r"\.[bhsd]\[\d+\]", parts[0] if parts else ""):
            read |= wrote
    for i, part in enumerate(parts):                 # [x1, #8]! and [x1], #8 change x1
        if part.startswith("[") and (part.endswith("!") or i + 1 < len(parts)):
            wrote |= set(registers(part.split(",")[0]))
    if op == "eor" and len(parts) == 3 and parts[1] == parts[2]:
        read = set()
    return read, wrote


class Module:
    def __init__(self, path):
        self.name = pathlib.Path(path).stem
        self.ops, self.at, self.names = [], {}, []       # (op, text, line), label -> index
        self.globals, self.fixed = set(), []
        section, place = True, ".text"
        for number, line in enumerate(open(path), 1):
            line = line.split("//")[0].rstrip()
            label = re.match(r"([A-Za-z_.$][\w.$]*):", line)
            if label:
                self.at[label[1]] = len(self.ops)
                if section and not label[1].startswith(".L"):
                    self.names.append(label[1])
                line = line[label.end():]
            word = line.split(None, 1)
            if not word:
                continue
            if word[0].startswith("."):
                if word[0] in (".xword", ".quad", ".8byte") and place.startswith((".text", ".rodata", "__TEXT")):
                    self.fixed += [(number, name) for name in split(word[1]) if re.fullmatch(r"[A-Za-z_.$][\w.$]*([+-]\d+)?", name)]
                if word[0] in (".text", ".section", ".data", ".bss"):
                    place = word[1] if word[0] == ".section" else word[0]
                    section = word[0] == ".text" or line.split()[1:2] == [".text"]
                if word[0] in (".globl", ".global"):
                    self.globals.add(word[1].strip())
                continue
            self.ops.append((word[0], word[1].strip() if len(word) > 1 else "", number))
        n = len(self.ops)
        self.next, self.read, self.wrote, self.calls = [()] * n, [set()] * n, [set()] * n, {}
        for i, (op, text, number) in enumerate(self.ops):
            after = (i + 1,) if i + 1 < n else ()
            if op in ("ret", "br"):
                self.next[i] = (); self.read[i] = set(registers(text)); continue
            if op in ("bl", "blr"):
                self.calls[i] = text if op == "bl" else None
                self.next[i] = after; self.read[i] = set(registers(text)) if op == "blr" else set(); continue
            if op == "b":
                self.next[i] = (self.at[text],) if text in self.at else ()
                if not self.next[i]:
                    self.calls[i] = text             # it ends with another function: nothing of this one lives behind it
                continue
            if op.startswith("b.") or op in ("cbz", "cbnz", "tbz", "tbnz"):
                target = split(text)[-1]
                if target not in self.at:
                    sys.exit(f"{path}:{number}: where is {target}?")
                self.next[i] = after + (self.at[target],)
                self.read[i], _ = effect(op, text.rsplit(",", 1)[0] if "," in text else ""); continue
            self.next[i] = after
            self.read[i], self.wrote[i] = effect(op, text)
        self.body = {f: self.reach(self.at[f]) for f in self.names if self.at[f] < n}
        self.changes = {f: set() for f in self.body}
        busy = True
        while busy:                                      # what a function of this module changes, with all that it calls
            busy = False
            for f, body in self.body.items():
                now = set()
                kept = self.kept(body)
                for i in body:
                    now |= self.wrote[i]
                    if i in self.calls:
                        now |= self.destroyed(self.calls[i])
                now -= kept
                if now != self.changes[f]:
                    self.changes[f] = now; busy = True
        # live behind each instruction
        self.live = [set() for _ in range(n)]
        before = [set() for _ in range(n)]
        who = [[] for _ in range(n)]
        for i in range(n):
            for j in self.next[i]:
                who[j].append(i)
        work = list(range(n))
        while work:
            i = work.pop()
            out = set().union(*(before[j] for j in self.next[i])) if self.next[i] else set()
            self.live[i] = out
            gone = self.wrote[i] | (self.destroyed(self.calls[i]) if i in self.calls else set())
            into = (out - gone) | self.read[i]
            if i in self.calls and self.calls[i] in self.body:
                into |= self.wants(self.calls[i], before)
            if into != before[i]:
                before[i] = into; work.extend(who[i])
        self.before = before

    def wants(self, f, before):
        return before[self.at[f]] & (LOOSE | SAVED)

    def destroyed(self, f):
        return self.changes[f] if f in self.body else LOOSE

    def reach(self, start):
        seen, work = set(), [start]
        while work:
            i = work.pop()
            if i not in seen:
                seen.add(i); work.extend(self.next[i])
        return seen

    def kept(self, body):
        """saved registers that this function stores to its frame and loads from it"""
        stored, loaded = set(), set()
        for i in body:
            op, text, _ = self.ops[i]
            if "[sp" in text or "[x29" in text:
                parts = split(text)
                if op in ("stp", "str"):
                    stored |= set(registers(" ".join(parts[:2 if op == "stp" else 1])))
                if op in ("ldp", "ldr"):
                    loaded |= set(registers(" ".join(parts[:2 if op == "ldp" else 1])))
        return stored & loaded & (SAVED | {"x29", "x30"} | {f"v{i}" for i in range(8, 16)})

    def report(self):
        found = [(line, f"address: that of {name} stands in memory that can't be changed: RELRO") for line, name in self.fixed]
        for f in self.names:
            if f in self.body and f in self.globals:
                for r in sorted(self.changes[f] & SAVED):
                    found.append((self.ops[self.at[f]][2], f"saved: {f} changes {r} and doesn't put it back"))
        owner = {}
        for f, body in self.body.items():
            for i in body:
                owner.setdefault(i, f)
        for i, callee in self.calls.items():
            if not self.next[i]:
                continue
            hurt = self.live[i] & self.destroyed(callee) - {"x0"}
            inside = callee in self.body
            if inside and not ALL:
                continue
            if inside:
                hurt -= self.before[self.at[callee]]     # it takes the register, and gives it back changed: an answer
                hurt = {r for r in hurt if self.set_before(i, r)}
            for r in sorted(hurt):
                found.append((self.ops[i][2], f"live: {r} is needed behind the call of {callee or 'a function'} in {owner.get(i, '?')}, which {'changes it' if inside else 'may change it'}"))
        return sorted(set(found))

    def set_before(self, call, r):
        """does a value that the caller put into r reach this call?"""
        if not hasattr(self, "who"):
            self.who = [[] for _ in self.ops]
            for i, after in enumerate(self.next):
                for j in after:
                    self.who[j].append(i)
        seen, work = set(), list(self.who[call])
        while work:
            i = work.pop()
            if i in seen:
                continue
            seen.add(i)
            if r in self.wrote[i]:
                return True
            if i in self.calls and r in self.destroyed(self.calls[i]):
                continue
            work.extend(self.who[i])
        return False


ALL = "--all" in sys.argv
paths = [word for word in sys.argv[1:] if word != "--all"]
bad = 0
for path in paths:
    for line, what in Module(path).report():
        print(f"{pathlib.Path(path).stem}: {what}  ({pathlib.Path(path).name}:{line})")
        bad += 1
print(f"{bad} found in {len(paths)} modules")
sys.exit(1 if bad else 0)
