"""a2x.py IN.s OUT.s [--mac|--win]: x86-64 assembly from arm64 assembly, one instruction at a time.

IN.s is a module of arm-64/ for Linux with its macros expanded: clang -E, then llvm-mc -filetype=asm (build.sh does both). A module is
written once, for arm64, and this makes the other machine's. A file in x86-64/ with the same name is by hand, and wins.
It knows the forms that the modules use, and stops with the line of any other. test/a2x_test.py runs each form on both machines.

Homes      x0-x4 are rdi rsi rdx rcx r8, where SysV has a call's arguments. x19-x24 are rbx rbp r12-r15, which a callee keeps on both.
           x9 is r10 and x10 is r9. The others live in memory (a2x_home, one for all modules): the program has one thread, and who has to
           keep x25-x28 saves them, as the arm64 code says. rax and r11 are this program's own. v0-v7 are xmm0-7, v16-v21 xmm8-13, the
           others in memory.
Calls      After a call x0 is taken from rax, and before `ret` rax is set from x0: so C, the modules by hand and these can call each other.
           x5 and up as arguments, and x1 as a second result, work between translated functions only.
Frames     x30 has no home: `call` puts the way back on the stack. A frame that saves x30 is 8 bytes larger, so rsp is a multiple of
           16 at each call. x29 is the frame's address, kept only where a module reads it.
Flags      Few arm64 instructions touch them, and most of x86-64's do. So this finds out where flags are still needed, takes a form
           that leaves them alone there (lea, shlx, not), and saves them around the rest. After a compare C means the opposite.
"""
import re
import sys

REGS = {0: 'rdi', 1: 'rsi', 2: 'rdx', 3: 'rcx', 4: 'r8', 9: 'r10', 10: 'r9', 19: 'rbx', 20: 'rbp', 21: 'r12', 22: 'r13', 23: 'r14', 24: 'r15'}
VECTORS = {**{n: f'xmm{n}' for n in range(8)}, **{16 + n: f'xmm{8 + n}' for n in range(6)}}
LOW = {'rax': 'eax ax al', 'rbx': 'ebx bx bl', 'rcx': 'ecx cx cl', 'rdx': 'edx dx dl', 'rsi': 'esi si sil', 'rdi': 'edi di dil', 'rbp': 'ebp bp bpl',
       'rsp': 'esp sp spl', **{f'r{n}': f'r{n}d r{n}w r{n}b' for n in range(8, 16)}}
SIZE = {64: 'qword ptr', 32: 'dword ptr', 16: 'word ptr', 8: 'byte ptr'}
# a condition of arm64, after a compare or subtraction (SUB), after a logical instruction (LOGIC: C and V are 0), after an addition (ADD)
SUB = dict(eq='e', ne='ne', hs='ae', cs='ae', lo='b', cc='b', hi='a', ls='be', lt='l', ge='ge', gt='g', le='le', mi='s', pl='ns', vs='o', vc='no')
LOGIC = {c: SUB[c] for c in 'eq ne lt ge gt le mi pl'.split()}
ADD = {**{c: SUB[c] for c in 'eq ne lt ge gt le mi pl vs vc'.split()}, 'hs': 'b', 'cs': 'b', 'lo': 'ae', 'cc': 'ae'}
MAPS = {'SUB': SUB, 'LOGIC': LOGIC, 'ADD': ADD}
INVERSE = dict(e='ne', ne='e', ae='b', b='ae', a='be', be='a', l='ge', ge='l', g='le', le='g', s='ns', ns='s', o='no', no='o')
SETS = {'cmp': 'SUB', 'subs': 'SUB', 'negs': 'SUB', 'cmn': 'SUB', 'ccmp': 'SUB', 'tst': 'LOGIC', 'ands': 'LOGIC', 'bics': 'LOGIC', 'adds': 'ADD'}
READS = {'csel', 'csinc', 'csinv', 'csneg', 'cinc', 'cinv', 'cneg', 'cset', 'csetm', 'ccmp'}
KEEPS = re.compile(r'(mov|movzx|movsx|movsxd|movabs|lea|shlx|shrx|sarx|rorx|not|bswap|v\w+|push|pop|set\w+|cmov\w+|j\w+|\.set)\b')
LOADS = {'ldr': None, 'ldur': None, 'ldrb': 8, 'ldurb': 8, 'ldrh': 16, 'ldurh': 16, 'ldrsb': -8, 'ldursb': -8, 'ldrsh': -16, 'ldursh': -16,
         'ldrsw': -32, 'ldursw': -32}
STORES = {'str': None, 'stur': None, 'strb': 8, 'sturb': 8, 'strh': 16, 'sturh': 16}


class Refused(Exception):
    pass


def split(text):
    """The operands: at commas outside of brackets."""
    out, depth, now = [], 0, ''
    for c in text:
        depth += c in '[{(' and 1 or c in ']})' and -1 or 0
        if c == ',' and depth == 0:
            out.append(now.strip())
            now = ''
        else:
            now += c
    return out + [now.strip()] if now.strip() else out


def number(text):
    try:
        return int(text.lstrip('#'), 0)
    except ValueError:
        return None


class Line:
    def __init__(self, at, text):
        self.at, self.text, self.label, self.directive, self.op, self.args = at, text, None, None, None, []
        if re.fullmatch(r'[\w.$]+:', text):
            self.label = text[:-1]
        elif text.startswith('.') or re.match(r'[\w.$]+\s*=', text):
            self.directive = text
        else:
            words = text.split(None, 1)
            self.op, self.args = words[0], split(words[1]) if len(words) > 1 else []


class Module:
    def __init__(self, text, mac, win=False):
        self.mac, self.win, self.out, self.fresh, self.pool, self.v_homes, self.homes = mac, win, [], 0, {}, set(), set()
        self.lines = []
        for at, raw in enumerate(text.splitlines(), 1):
            for part in re.sub(r'\s*//.*', '', raw).split(';') if '"' not in raw else [raw]:
                part = part.strip()
                if part:
                    self.lines.append(Line(at, part))
        self.fold()
        self.flags()
        code = ' '.join(line.text for line in self.lines if line.op and not re.match(r'(stp\s+x29, x30|ldp\s+x29, x30|mov\s+x29, sp)', line.text))
        self.reads_x29 = bool(re.search(r'\bx29\b', code))

    # ---------------------------------------------------------------- before anything is written
    def fold(self):
        """mov and the movk's behind it are one number. rbit and clz of the same register count the zeros at the end."""
        out = []
        for line in self.lines:
            last = out[-1] if out else None
            if line.op == 'movk' and last is not None and last.op == 'mov' and last.args[0][1:] == line.args[0][1:] and number(last.args[1]) is not None:
                shift = int(line.args[2].split('#')[1]) if len(line.args) > 2 else 0
                bits = 64 if line.args[0][0] == 'x' else 32
                value = number(last.args[1]) % (1 << (64 if last.args[0][0] == 'x' else 32))
                value = value & ~(0xffff << shift) | number(line.args[1]) << shift
                last.args = [line.args[0], f'#{value % (1 << bits)}']
                continue
            if line.op == 'clz' and last is not None and last.op == 'rbit' and last.args[0] == line.args[0] == line.args[1]:
                last.op = 'ctz'
                continue
            out.append(line)
        self.lines = out
        for at, line in enumerate(out):
            line.index = at

    def flags(self):
        """line.keep: flags that are needed later live through it. line.kind: which instruction made the flags that it reads."""
        code = self.lines
        labels = {line.label: i for i, line in enumerate(code) if line.label}
        n = len(code)
        after = []
        for i, line in enumerate(code):
            op, to = line.op, []
            target = labels.get(line.args[-1]) if line.args else None
            if op == 'b':
                to = [target] if target is not None else []
            elif op in ('ret', 'br'):
                to = []
            else:
                to = [i + 1] if i + 1 < n else []
                if op and (op.startswith('b.') or op in ('cbz', 'cbnz', 'tbz', 'tbnz')):
                    if target is None:
                        raise Refused(f'line {line.at}: a branch to another module: {line.text}')
                    to.append(target)
            after.append(to)
        live, changed = [False] * (n + 1), True
        while changed:
            changed = False
            for i in range(n - 1, -1, -1):
                op = code[i].op
                now = bool(op) and (op in READS or op.startswith('b.')) or (any(live[j] for j in after[i]) and op not in SETS)
                if now and op in ('bl', 'blr') and not (op in READS):
                    raise Refused(f'line {code[i].at}: flags as the answer of a call: return it in x0: {code[i].text}')
                if now != live[i]:
                    live[i], changed = now, True
        kinds, todo = [set() for _ in range(n + 1)], list(range(n))
        while todo:
            i = todo.pop()
            op = code[i].op
            given = {SETS[op]} if op in SETS else kinds[i]
            for j in after[i]:
                if not given <= kinds[j]:
                    kinds[j] |= given
                    todo.append(j)
        for i, line in enumerate(code):
            line.keep = any(live[j] for j in after[i]) and line.op not in SETS
            line.kind = kinds[i]

    # ---------------------------------------------------------------- small helpers
    def put(self, *lines):
        self.out.extend(lines)

    def new(self):
        self.fresh += 1
        return f'.Lx{self.fresh}'

    def symbol(self, text):
        """name or name+4, as the object format spells it."""
        if not self.mac:
            return text
        return re.sub(r'(?<![\w.$])([A-Za-z_][\w$]*|\.L[\w$]*)', lambda m: 'L' + m[1][2:] if m[1].startswith('.L') else '_' + m[1], text)

    def condition(self, name):
        found = {MAPS[kind].get(name) for kind in self.now.kind}
        if len(found) != 1 or None in found:
            raise Refused(f'condition {name} after {sorted(self.now.kind)}')
        return found.pop()

    @staticmethod
    def name(reg, bits):
        return reg if bits == 64 else LOW[reg].split()[{32: 0, 16: 1, 8: 2}[bits]]

    def place(self, word):
        """x19 or w19: (x86 register, None), or (None, the label of its home). sp is rsp. The zero register is (None, None)."""
        if word == 'sp':
            return 'rsp', None
        if word in ('xzr', 'wzr'):
            return None, None
        m = re.fullmatch(r'[xw](\d+)', word)
        if not m:
            raise Refused(f'operand {word}')
        n = int(m[1])
        if n in REGS:
            return REGS[n], None
        if n == 30 or n == 18:
            raise Refused(f'{word} here')
        self.homes.add(n)
        return None, f'.Lhome+{8 * n}'

    @staticmethod
    def bits(word):
        return 32 if word.startswith('w') else 64

    def rm(self, word, bits=None):
        """An operand that may be in memory."""
        bits = bits or self.bits(word)
        reg, home = self.place(word)
        return self.name(reg, bits) if reg else f'{SIZE[bits]} [rip + {home}]'

    def use(self, word, own, bits=None):
        """A register with its value: its home, or `own` (rax or r11), loaded."""
        bits = bits or self.bits(word)
        reg, home = self.place(word)
        if reg:
            return self.name(reg, bits)
        if home is None:
            self.put(f'mov {self.name(own, 32)}, 0')
        else:
            self.put(f'mov {self.name(own, bits)}, {SIZE[bits]} [rip + {home}]')
        return self.name(own, bits)

    def load(self, into, word, bits=None):
        """Its value into rax or r11, always."""
        bits = bits or self.bits(word)
        got = self.use(word, into, bits)
        if got != self.name(into, bits):
            self.put(f'mov {self.name(into, bits)}, {got}')
        return self.name(into, bits)

    def store(self, word, own, bits=None):
        """The result is in `own`. A 32-bit result has cleared the upper half already."""
        reg, home = self.place(word)
        if reg:
            bits = bits or self.bits(word)
            if reg != own:
                self.put(f'mov {self.name(reg, bits)}, {self.name(own, bits)}')
        elif home:
            self.put(f'mov qword ptr [rip + {home}], {own}')

    def target(self, word, own='rax'):
        """Where a result may be made: its register, or `own`."""
        return self.place(word)[0] or own

    def constant(self, into, value, bits=64):
        value %= 1 << bits
        if value < 1 << 32:
            self.put(f'mov {self.name(into, 32)}, {value}')
        elif value >= (1 << 64) - (1 << 31):
            self.put(f'mov {into}, {value - (1 << 64)}')
        else:
            self.put(f'movabs {into}, {value}')
        return self.name(into, bits)

    @staticmethod
    def signed(value, bits):
        """The number as an immediate of 32 bits with its sign, or None."""
        value %= 1 << bits
        value -= (1 << bits) if value >> (bits - 1) else 0
        return value if -(1 << 31) <= value < 1 << 31 else None

    @staticmethod
    def is_length(word):
        return re.fullmatch(r'#?[A-Za-z_.$][\w.$]*([+-][\w.$]+)*', word) and not re.fullmatch(r'[xw]\d+|sp|[xw]zr', word)

    def operand(self, args, bits, own='r11'):
        """The last operand of add, cmp, and ..: an immediate as int, or an operand string; args are the words from it on."""
        if len(args) == 1 and self.is_length(args[0]):
            label = self.new()                       # a length, or a sum of some, that the assembler works out
            self.put(f'.set {label}, {self.symbol(args[0].lstrip("#"))}', f'mov {self.name(own, 32)}, offset {label}')
            return self.name(own, bits)
        value = number(args[0]) if args[0].startswith('#') else None
        if args[0].startswith('#'):
            if value is None:
                raise Refused(f'operand {args[0]}')
            if len(args) > 1:
                value <<= int(args[1].split('#')[1])
            return value
        if len(args) == 1:
            if self.place(args[0]) == (None, None):
                return 0
            return self.rm(args[0], bits)
        kind, _, count = args[1].partition(' ')
        count = int(count.lstrip('#') or 0)
        if kind in ('uxtw', 'sxtw'):
            if kind == 'uxtw':
                self.put(f'mov {self.name(own, 32)}, {self.rm(args[0], 32)}')
            else:
                self.put(f'movsxd {own}, {self.rm(args[0], 32)}')
            if count:
                self.put(f'shl {own}, {count}')
            return own
        self.load(own, args[0], bits)
        self.put(f"{ {'lsl': 'shl', 'lsr': 'shr', 'asr': 'sar', 'ror': 'ror'}[kind] } {self.name(own, bits)}, {count}")
        return self.name(own, bits)

    # ---------------------------------------------------------------- the whole file
    def run(self):
        text = []
        for line in self.lines:
            self.now, self.out = line, []
            try:
                if line.label:
                    text.append(self.symbol(line.label) + ':')
                    continue
                if line.directive:
                    text += self.directive(line.directive)
                    continue
                handler = getattr(self, 'op_' + line.op.replace('.', '_'), None) or self.group(line.op)
                handler(*line.args)
            except Refused as why:
                raise Refused(f'line {line.at}: {line.text}: {why}') from None
            except (TypeError, IndexError, KeyError, AttributeError) as why:
                raise Refused(f'line {line.at}: {line.text}: a form that a2x.py has not seen ({why!r})') from None
            if line.keep and any(not KEEPS.match(x) for x in self.out):
                if any(re.match(r'j\w+|call|ret', x) and x.split()[-1] + ':' not in self.out for x in self.out):   # out of this instruction
                    raise Refused(f'line {line.at}: {line.text}: a branch while flags are needed')
                self.out = ['pushfq', 'pop qword ptr [rip + .Lflags]', *self.out, 'push qword ptr [rip + .Lflags]', 'popfq']
            text += ['    ' + x if not x.endswith(':') else x for x in self.out]
        head = ['# made by br/tools/a2x.py from the arm64 module: change that one', '.intel_syntax noprefix']
        tail = []
        if self.pool:
            tail += ['.section __TEXT,__const' if self.mac else '.section .rdata,"dr"' if self.win else '.section .rodata,"a",@progbits', '.p2align 4']
            for value, label in self.pool.items():
                tail += [f'{label}: .byte ' + ', '.join(str(b) for b in value)]
        size, vectors = 256, 512
        home = '_a2x_home' if self.mac else 'a2x_home'
        if not self.win:
            tail.append(f'.private_extern {home}\n.comm {home}, {size + vectors + 64}, 4' if self.mac else f'.hidden {home}\n.comm {home}, {size + vectors + 64}, 16')
        if not self.mac and not self.win:
            tail.append('.section .note.GNU-stack,"",@progbits')
        joined = '\n'.join(head + text + tail) + '\n'
        for name, at in (('vhome', size), ('flags', size + vectors), ('kept', size + vectors + 8), ('home', 0)):
            joined = joined.replace(f'.L{name}', f'{home}+{at}' if at else home)
        if self.mac:   # what this program named itself. Names of the module are changed already
            joined = re.sub(r'\.L(x\d+|q\d+)\b', r'L\1', joined)
        return joined

    def directive(self, text):
        word = text.split()[0]
        if word in ('.type', '.size', '.hidden', '.globl') and (self.mac or self.win):
            name = self.symbol(text.split()[1].split(',')[0])
            if self.win:
                return [f'.globl {name}'] if word == '.globl' else []
            return {'.globl': [f'.globl {name}'], '.hidden': [f'.private_extern {name}']}.get(word, [])
        if word == '.section':
            if '.note.GNU-stack' in text:
                return []
            if self.mac:
                kinds = {'.rodata': '__TEXT,__const', '.data.rel.ro': '__DATA,__const'}
                return ['.section ' + kinds[text.split()[1].split(',')[0]]]
            if self.win:
                sec = text.split()[1].split(',')[0]
                if sec == '.rodata' or sec.startswith('.rodata.') or sec == '.data.rel.ro' or sec.startswith('.data.rel.ro.'):
                    return ['.section .rdata,"dr"']
                if sec == '.bss' or sec.startswith('.bss'):
                    return ['.section .bss$m,"bw"']
            return [text]
        if word == '.bss' and self.win:
            return ['.section .bss$m,"bw"']
        if word in ('.ascii', '.asciz', '.string', '.byte', '.zero', '.space', '.p2align', '.text', '.data', '.bss') and (
                word in ('.ascii', '.asciz', '.string') or not re.search(r'[A-Za-z_]{2}', text[len(word):])):
            return [text]
        for old, new in (('.xword', '.quad'), ('.word', '.long'), ('.hword', '.short'), ('.byte', '.byte'), ('.globl', '.globl'),
                         ('.hidden', '.hidden'), ('.size', '.size'), ('.set', '.set'), ('.comm', '.comm')):
            if word == old:
                return [new + ' ' + self.symbol(text[len(old):].strip())]
        if word == '.type':
            return [text]
        m = re.fullmatch(r'([\w.$]+)\s*=\s*(.+)', text)
        if m:
            return [f'.set {self.symbol(m[1])}, {self.symbol(m[2])}']
        if word in ('.file', '.ident', '.addrsig', '.addrsig_sym', '.build_version'):
            return []
        raise Refused(f'directive {word}')

    def group(self, op):
        if op.startswith('b.'):
            return lambda to: self.put(f'j{self.condition(op[2:])} {self.symbol(to)}')
        if op in LOADS or op in STORES:
            return lambda *args: self.memory(op, *args)
        if op in ('add', 'sub', 'adds', 'subs', 'and', 'orr', 'eor', 'ands', 'bic', 'bics'):
            return lambda *args: self.arithmetic(op, *args)
        raise Refused('an instruction that a2x.py does not know')

    # ---------------------------------------------------------------- control
    def op_b(self, to):
        self.put(f'jmp {self.symbol(to)}')

    def op_bl(self, to):
        self.put(f'call {self.symbol(to)}', 'mov rdi, rax')

    def op_blr(self, reg):
        self.put(f'call {self.rm(reg)}', 'mov rdi, rax')

    def op_br(self, reg):
        self.put(f'jmp {self.rm(reg)}')

    def op_ret(self, reg=None):
        if reg:   # `mov x15, x30` made room, so that calls between are aligned
            self.put('add rsp, 8')
        self.put('mov rax, rdi', 'ret')

    def zero_test(self, reg, jump, to):
        place = self.place(reg)
        self.put(f'test {self.rm(reg)}, {self.rm(reg)}' if place[0] else f'cmp {self.rm(reg)}, 0', f'{jump} {self.symbol(to)}')

    def op_cbz(self, reg, to):
        self.zero_test(reg, 'je', to)

    def op_cbnz(self, reg, to):
        self.zero_test(reg, 'jne', to)

    def bit_test(self, reg, bit, jump, to):
        bit, (own, home) = number(bit), self.place(reg)
        if home:
            self.put(f'test byte ptr [rip + {home}+{bit // 8}], {1 << bit % 8}')
        elif bit < 7:
            self.put(f'test {self.name(own, 8)}, {1 << bit}')
        elif bit < 31:
            self.put(f'test {self.name(own, 32)}, {1 << bit}')
        else:
            self.put(f'bt {own}, {bit}')
            jump = {'je': 'jae', 'jne': 'jb'}[jump]
        self.put(f'{jump} {self.symbol(to)}')

    def op_tbz(self, reg, bit, to):
        self.bit_test(reg, bit, 'je', to)

    def op_tbnz(self, reg, bit, to):
        self.bit_test(reg, bit, 'jne', to)

    # ---------------------------------------------------------------- moves and addresses
    def op_mov(self, to, source):
        if to.startswith('v'):
            return self.v_move(to, source)
        if to == 'x29' and source == 'sp' and not self.reads_x29:
            return
        if source == 'x30':   # a small function that calls without a frame. Its way back stays where it is
            if to != 'x15':
                raise Refused('only x15 may keep x30')
            return self.put('lea rsp, [rsp - 8]')
        if to == 'x30':
            if source != 'x15':
                raise Refused('only x15 may keep x30')
            return self.put('lea rsp, [rsp + 8]')
        bits, (reg, home) = self.bits(to), self.place(to)
        if source.startswith('#') or source in ('xzr', 'wzr'):
            value = 0 if source in ('xzr', 'wzr') else number(source)
            if value is None:
                return self.op_movz(to, source)
            value %= 1 << bits
            if reg:
                if value == 0 and not self.now.keep:
                    self.put(f'xor {self.name(reg, 32)}, {self.name(reg, 32)}')
                else:
                    self.constant(reg, value)
            elif self.signed(value, 64) is not None:
                self.put(f'mov qword ptr [rip + {home}], {self.signed(value, 64)}')
            else:
                self.constant('rax', value)
                self.store(to, 'rax')
            return
        if reg and reg == self.place(source)[0] and bits == 64:
            return
        if reg:
            self.put(f'mov {self.name(reg, bits)}, {self.rm(source, bits)}')
        else:
            got = self.use(source, 'rax', bits)
            if bits == 32 and got != 'eax':
                self.put(f'mov eax, {got}')
                got = 'eax'
            self.put(f"mov qword ptr [rip + {home}], {'rax' if bits == 32 else got}")

    def op_movz(self, to, source):
        """A length that the assembler works out."""
        own = self.target(to)
        label = self.new()
        self.put(f'.set {label}, {self.symbol(source.lstrip("#"))}', f'mov {self.name(own, 32)}, offset {label}')
        self.store(to, own)

    def op_movk(self, to, value, shift='lsl #0'):
        shift, bits = int(shift.split('#')[1]), self.bits(to)
        self.load('rax', to)
        self.constant('r11', ~(0xffff << shift), bits)
        self.put(f"and {self.name('rax', bits)}, {self.name('r11', bits)}")
        self.constant('r11', number(value) << shift, bits)
        self.put(f"or {self.name('rax', bits)}, {self.name('r11', bits)}")
        self.store(to, 'rax')

    def op_adrp(self, to, name):
        """The whole address at once. The :lo12: that follows adds nothing."""
        own = self.target(to)
        self.put(f'lea {own}, [rip + {self.symbol(name)}]')
        self.store(to, own)

    def op_adr(self, to, name):
        self.op_adrp(to, name)

    # ---------------------------------------------------------------- arithmetic
    def arithmetic(self, op, to, first, *rest):
        bits = self.bits(to)
        if to.startswith('v'):
            return self.v_three(op, to, first, *rest)
        if rest[0].startswith(':lo12:'):
            return self.op_mov(to, first)
        if to == 'sp':
            return self.frame(op, first, *rest)
        flags, base = op in ('adds', 'subs', 'ands', 'bics'), op.removesuffix('s') if op in ('adds', 'subs', 'ands', 'bics') else op
        reg, home = self.place(to)
        value = self.operand(rest, bits)
        keep = self.now.keep
        if isinstance(value, int) and base in ('add', 'sub') and not flags:
            step = -value if base == 'sub' else value
            step = step - (1 << 64) if step >= 1 << 63 else step
            if self.signed(step, 64) is None:
                raise Refused('a step that is too long')
            if to == first and not keep:
                if reg:
                    return self.put(f'{base} {self.name(reg, bits)}, {value}')
                if bits == 64:
                    return self.put(f'{base} qword ptr [rip + {home}], {value}')
            own = self.target(to)
            self.put(f"lea {self.name(own, bits)}, [{self.use(first, 'rax', 64)} {'-' if step < 0 else '+'} {abs(step)}]")
            return self.store(to, own)
        if isinstance(value, int) and self.signed(value, bits) is None:
            value = self.constant('r11', value, bits)
        elif isinstance(value, int):
            value = self.signed(value, bits)
        if base == 'add' and not flags and (keep or to not in (first, rest[0])) and len(rest) == 1:
            second = 'r11' if self.is_length(rest[0]) else self.use(rest[0], 'r11', 64)
            own = self.target(to)
            self.put(f"lea {self.name(own, bits)}, [{self.use(first, 'rax', 64)} + {second}]")
            return self.store(to, own)
        if base == 'add' and not flags and len(rest) == 2 and re.fullmatch(r'lsl #[123]', rest[1]) and first not in ('xzr', 'wzr'):
            while self.out:   # the shift that operand() has put out isn't needed
                self.out.pop()
            second = self.use(rest[0], 'r11', 64)
            own = self.target(to)
            self.put(f"lea {self.name(own, bits)}, [{self.use(first, 'rax', 64)} + {second}*{1 << int(rest[1][-1])}]")
            return self.store(to, own)
        if base == 'sub' and keep and len(rest) == 1:
            if not self.is_length(rest[0]):
                self.load('r11', rest[0], 64)
            self.put('not r11')
            own = self.target(to)
            self.put(f"lea {self.name(own, bits)}, [{self.use(first, 'rax', 64)} + r11 + 1]")
            return self.store(to, own)
        if base == 'bic':
            if not isinstance(value, str):
                raise Refused('bic of a number')
            if '[' in value:
                value = self.load('r11', rest[0], bits)
            own = self.target(to)
            self.put(f"andn {self.name(own, bits)}, {value}, {self.rm(first, bits) if self.place(first) != (None, None) else self.use(first, 'rax', bits)}")
            return self.store(to, own)
        word = {'add': 'add', 'sub': 'sub', 'and': 'and', 'orr': 'or', 'eor': 'xor'}[base]
        same = len(rest) == 1 and rest[0] == to
        if reg and to == first:
            return self.put(f'{word} {self.name(reg, bits)}, {value}')
        if reg and same and word != 'sub':
            if self.place(first) == (None, None):
                value = 0
                return self.put(f'{word} {self.name(reg, bits)}, 0')
            return self.put(f'{word} {self.name(reg, bits)}, {self.rm(first, bits)}')
        own = reg if reg and not same and not (len(rest) > 1 and self.place(rest[0])[0] == reg) else 'rax'
        if word == 'or' and first in ('xzr', 'wzr') and not flags:
            self.put(f'mov {self.name(own, bits)}, {value}')
        else:
            self.load(own, first, bits)
            self.put(f'{word} {self.name(own, bits)}, {value}')
        self.store(to, own)

    def frame(self, op, *rest):
        """sp moves. If x30 is saved at the new sp, or was read back from there, the way back is part of the frame: 8 bytes more."""
        first, *more = rest
        if first != 'sp':
            raise Refused('sp from another register')
        at = self.now.index
        value = self.operand(more, 64)
        if not isinstance(value, int) or value % 16:
            raise Refused('a frame is a multiple of 16')
        beside = self.lines[at + 1].text if op == 'sub' else self.lines[at - 1].text
        if re.match(r'(stp|ldp)\s+x29, x30, \[sp\]$', beside):
            value += 8
        sign = '-' if op == 'sub' else '+'
        self.put(f'lea rsp, [rsp {sign} {value}]' if self.now.keep else f'{op} rsp, {value}')

    def op_neg(self, to, source, *shift):
        own, bits = 'rax', self.bits(to)
        self.load('rax', source, 64)
        if shift:
            self.put(f"shl {self.name('rax', bits)}, {int(shift[0].split('#')[1])}")
        self.put('not rax', f"lea {self.name('rax', bits)}, [rax + 1]")
        self.store(to, own)

    def op_mvn(self, to, source):
        bits, own = self.bits(to), self.target(to)
        self.load(own, source, bits)
        self.put(f'not {self.name(own, bits)}')
        self.store(to, own)

    def op_cmp(self, first, *rest):
        bits = self.bits(first)
        value = self.operand(rest, bits)
        if value == 0 and self.place(first)[0]:
            reg = self.rm(first, bits)
            return self.put(f'test {reg}, {reg}')
        if isinstance(value, int):
            small = self.signed(value, bits)
            value = self.constant('r11', value, bits) if small is None else small
        left = self.rm(first, bits) if self.place(first)[0] or isinstance(value, int) and self.place(first)[1] else self.use(first, 'rax', bits)
        self.put(f'cmp {left}, {value}')

    def op_cmn(self, first, *rest):
        value = self.operand(rest, self.bits(first))
        if not isinstance(value, int) or value == 0:
            raise Refused('cmn takes a number here')
        self.put(f"cmp {self.rm(first)}, {-value}")

    def op_tst(self, first, *rest):
        bits = self.bits(first)
        value = self.operand(rest, bits)
        if isinstance(value, int):
            small = self.signed(value, bits)
            value = self.constant('r11', value, bits) if small is None else small
            return self.put(f'test {self.rm(first, bits)}, {value}')
        left = self.use(first, 'rax', bits)
        self.put(f'test {value}, {left}')

    def op_ccmp(self, first, second, nzcv, condition):
        bits, nzcv, jump = self.bits(first), number(nzcv), self.condition(condition)
        if nzcv & 1:
            raise Refused('V set')
        left, value = self.use(first, 'rax', bits), self.operand([second], bits)
        hit, end = self.new(), self.new()
        byte = (nzcv >> 3 & 1) << 7 | (nzcv >> 2 & 1) << 6 | 2 | (~nzcv >> 1 & 1)
        self.put(f'j{jump} {hit}', 'xor eax, eax', f'mov eax, {byte << 8}', 'sahf', f'jmp {end}', f'{hit}:', f'cmp {left}, {value}', f'{end}:')

    # ---------------------------------------------------------------- choices
    def op_cset(self, to, condition):
        own, c = self.target(to), self.condition(condition)
        self.put(f'set{c} {self.name(own, 8)}', f'movzx {self.name(own, 32)}, {self.name(own, 8)}')
        self.store(to, own)

    def op_csetm(self, to, condition):
        self.put(f'set{INVERSE[self.condition(condition)]} al', 'movzx eax, al', f"lea {self.name('rax', self.bits(to))}, [rax - 1]")
        self.store(to, 'rax')

    def choose(self, to, condition):
        """r11 if the condition holds, else rax."""
        bits = self.bits(to)
        self.put(f"cmov{condition} {self.name('rax', bits)}, {self.name('r11', bits)}")
        self.store(to, 'rax')

    def op_csel(self, to, first, second, condition):
        bits, c, reg = self.bits(to), self.condition(condition), self.place(to)[0]
        nothing = (None, None)
        if reg and to == second and self.place(first) != nothing:
            return self.put(f'cmov{c} {self.name(reg, bits)}, {self.rm(first, bits)}', *self.clear(reg, bits))
        if reg and to == first and self.place(second) != nothing:
            return self.put(f'cmov{INVERSE[c]} {self.name(reg, bits)}, {self.rm(second, bits)}', *self.clear(reg, bits))
        self.load('rax', second, bits)
        if self.place(first) == nothing:
            self.load('r11', first, bits)
            return self.choose(to, c)
        self.put(f"cmov{c} {self.name('rax', bits)}, {self.rm(first, bits)}")
        self.store(to, 'rax')

    @staticmethod
    def clear(reg, bits):
        return []   # cmov with a 32-bit register clears the upper half also where it doesn't move

    def op_csinc(self, to, first, second, condition):
        bits = self.bits(to)
        self.load('rax', second, 64 if second != 'wzr' else 32)
        self.put(f"lea {self.name('rax', bits)}, [rax + 1]")
        self.load('r11', first, bits)
        self.choose(to, self.condition(condition))

    def op_csinv(self, to, first, second, condition):
        bits = self.bits(to)
        self.load('rax', second, bits)
        self.put(f"not {self.name('rax', bits)}")
        self.load('r11', first, bits)
        self.choose(to, self.condition(condition))

    def op_csneg(self, to, first, second, condition):
        bits = self.bits(to)
        self.load('rax', second, bits)
        self.put('not rax', f"lea {self.name('rax', bits)}, [rax + 1]")
        self.load('r11', first, bits)
        self.choose(to, self.condition(condition))

    def op_cinv(self, to, source, condition):
        bits = self.bits(to)
        self.load('rax', source, bits)
        self.put('mov r11, rax', f"not {self.name('r11', bits)}")
        self.choose(to, self.condition(condition))

    def op_cinc(self, to, source, condition):
        bits = self.bits(to)
        self.load('rax', source, bits)
        self.put(f"lea {self.name('r11', bits)}, [rax + 1]")
        self.choose(to, self.condition(condition))

    def op_cneg(self, to, source, condition):
        bits = self.bits(to)
        self.load('rax', source, bits)
        self.put('mov r11, rax', 'not r11', f"lea {self.name('r11', bits)}, [r11 + 1]")
        self.choose(to, self.condition(condition))

    # ---------------------------------------------------------------- products, bits
    def op_mul(self, to, first, second):
        bits = self.bits(to)
        self.load('rax', first, bits)
        self.put(f"imul {self.name('rax', bits)}, {self.rm(second, bits)}")
        self.store(to, 'rax')

    def op_madd(self, to, first, second, more):
        bits = self.bits(to)
        self.load('rax', first, bits)
        self.put(f"imul {self.name('rax', bits)}, {self.rm(second, bits)}")
        if self.place(more) != (None, None):
            self.put(f"add {self.name('rax', bits)}, {self.rm(more, bits)}")
        self.store(to, 'rax')

    def op_msub(self, to, first, second, more):
        bits = self.bits(to)
        self.load('rax', first, bits)
        self.put(f"imul {self.name('rax', bits)}, {self.rm(second, bits)}")
        self.load('r11', more, bits)
        self.put(f"sub {self.name('r11', bits)}, {self.name('rax', bits)}")
        self.store(to, 'r11')

    def wide(self, to, first, second, *steps):
        """rax and rdx are the machine's for a long product or a division. rdx is x2's."""
        bits = self.bits(to)
        self.load('r11', second, bits)
        self.load('rax', first, bits)
        self.put('mov qword ptr [rip + .Lkept], rdx', *steps, 'mov rdx, qword ptr [rip + .Lkept]')
        self.store(to, 'rax')

    def op_udiv(self, to, first, second):
        """A division by 0 is 0."""
        r11, none, end = self.name('r11', self.bits(to)), self.new(), self.new()
        self.wide(to, first, second, f'test {r11}, {r11}', f'je {none}', 'xor edx, edx', f'div {r11}', f'jmp {end}', f'{none}:', 'xor eax, eax', f'{end}:')

    def op_umulh(self, to, first, second):
        self.wide(to, first, second, 'mul r11', 'mov rax, rdx')

    def shift(self, word, to, first, second):
        bits, value = self.bits(to), number(second) if second.startswith('#') else None
        own = self.target(to)
        if value is None:   # by a register: only its low bits count, on both
            self.put(f'{word}x {self.name(own, bits)}, {self.rm(first, bits)}, {self.use(second, "r11", bits)}')
        elif self.now.keep:
            count = self.constant('r11', value, bits)
            self.put(f'{word}x {self.name(own, bits)}, {self.rm(first, bits)}, {count}')
        else:
            self.load(own, first, bits)
            self.put(f'{word} {self.name(own, bits)}, {value}')
        self.store(to, own)

    def op_lsl(self, *args):
        self.shift('shl', *args)

    def op_lsr(self, *args):
        self.shift('shr', *args)

    def op_asr(self, *args):
        self.shift('sar', *args)

    def op_ror(self, to, first, second):
        own, bits = self.target(to), self.bits(to)
        self.put(f'rorx {self.name(own, bits)}, {self.rm(first, bits)}, {number(second)}')
        self.store(to, own)

    def op_ubfx(self, to, source, low, count):
        low, count, bits = number(low), number(count), self.bits(to)
        self.load('rax', source, bits)
        if low:
            self.put(f"shr {self.name('rax', bits)}, {low}")
        if low + count < bits:
            if count < 32:
                self.put(f'and eax, {(1 << count) - 1}')
            else:
                self.constant('r11', (1 << count) - 1)
                self.put('and rax, r11')
        self.store(to, 'rax')

    def insert(self, to, bits, mask):
        """rax has the new bits in their place, `mask` says which."""
        self.constant('r11', ~mask, bits)
        self.put(f"and {self.name('r11', bits)}, {self.rm(to, bits)}", f"or {self.name('rax', bits)}, {self.name('r11', bits)}")
        self.store(to, 'rax')

    def op_bfi(self, to, source, low, count):
        low, count, bits = number(low), number(count), self.bits(to)
        self.load('rax', source, bits)
        self.constant('r11', (1 << count) - 1, bits)
        self.put(f"and {self.name('rax', bits)}, {self.name('r11', bits)}")
        if low:
            self.put(f"shl {self.name('rax', bits)}, {low}")
        self.insert(to, bits, ((1 << count) - 1) << low)

    def op_bfxil(self, to, source, low, count):
        low, count, bits = number(low), number(count), self.bits(to)
        self.load('rax', source, bits)
        if low:
            self.put(f"shr {self.name('rax', bits)}, {low}")
        self.constant('r11', (1 << count) - 1, bits)
        self.put(f"and {self.name('rax', bits)}, {self.name('r11', bits)}")
        self.insert(to, bits, (1 << count) - 1)

    def op_uxth(self, to, source):
        own = self.target(to)
        self.put(f'movzx {self.name(own, 32)}, {self.rm(source, 16)}')
        self.store(to, own)

    def op_uxtb(self, to, source):
        own = self.target(to)
        self.put(f'movzx {self.name(own, 32)}, {self.rm(source, 8)}')
        self.store(to, own)

    def longer(self, to, source, bits):
        own = self.target(to)
        self.put(f"{'movsxd' if bits == 32 else 'movsx'} {self.name(own, self.bits(to))}, {self.rm(source, bits)}")
        self.store(to, own)

    def op_sxtw(self, to, source):
        self.longer(to, source, 32)

    def op_sxth(self, to, source):
        self.longer(to, source, 16)

    def op_sxtb(self, to, source):
        self.longer(to, source, 8)

    def op_rev(self, to, source):
        own, bits = self.target(to), self.bits(to)
        self.load(own, source, bits)
        self.put(f'bswap {self.name(own, bits)}')
        self.store(to, own)

    def op_rev16(self, to, source):
        if self.bits(to) != 32:
            raise Refused('rev16 of 64 bits')
        self.load('rax', source, 32)
        self.put('bswap eax', 'rorx eax, eax, 16')
        self.store(to, 'rax')

    def op_clz(self, to, source):
        own, bits = self.target(to), self.bits(to)
        self.put(f'lzcnt {self.name(own, bits)}, {self.rm(source, bits)}')
        self.store(to, own)

    def op_ctz(self, to, source):
        own, bits = self.target(to), self.bits(to)
        self.put(f'tzcnt {self.name(own, bits)}, {self.rm(source, bits)}')
        self.store(to, own)

    # ---------------------------------------------------------------- memory
    def address(self, word, after=None):
        """(an operand without its size, what moves the base afterwards). It may use rax for the base and r11 for the index."""
        m = re.fullmatch(r'\[(.*)\](!?)', word)
        base, *rest = split(m[1])
        step = 0
        if m[2]:   # [x1, #4]!: moved before
            step, rest = number(rest[0]), []
            self.move(base, step)
        reg = self.use(base, 'rax', 64)
        if not rest:
            text = f'[{reg}]'
        elif rest[0].startswith('#'):
            text = f'[{reg} + {number(rest[0])}]'.replace('+ -', '- ')
        elif rest[0].startswith(':lo12:'):
            text = f'[{reg}]'
        else:
            kind, _, count = (rest[1] if len(rest) > 1 else 'lsl #0').partition(' ')
            count = int(count.lstrip('#') or 0)
            if kind == 'lsl':
                index = self.use(rest[0], 'r11', 64)
            elif kind == 'uxtw':
                index = self.load('r11', rest[0], 32) and 'r11'
            else:
                self.put(f'movsxd r11, {self.rm(rest[0], 32)}')
                index = 'r11'
            text = f'[{reg} + {index}*{1 << count}]' if count else f'[{reg} + {index}]'
        return text, (base, number(after)) if after else None

    def move(self, base, step):
        reg, home = self.place(base)
        if self.now.keep:
            if home:
                self.put(f'mov r11, qword ptr [rip + {home}]', f'lea r11, [r11 + {step}]', f'mov qword ptr [rip + {home}], r11')
            else:
                self.put(f'lea {reg}, [{reg} + {step}]')
        else:
            self.put(f'add {reg}, {step}' if reg else f'add qword ptr [rip + {home}], {step}')

    def memory(self, op, reg, where, after=None):
        text, later = self.address(where, after)
        if reg.startswith('q'):
            self.v_memory(op.startswith('ld'), 'v' + reg[1:], text)
        elif reg[0] in 'dsbh':
            raise Refused('a part of a vector')
        elif op in LOADS:
            size = LOADS[op]
            size = size or self.bits(reg)
            own = self.target(reg)
            if size == self.bits(reg):
                self.put(f'mov {self.name(own, size)}, {SIZE[size]} {text}')
            elif size > 0:
                self.put(f'movzx {self.name(own, 32)}, {SIZE[size]} {text}')
            else:
                self.put(f"{'movsxd' if size == -32 else 'movsx'} {self.name(own, self.bits(reg))}, {SIZE[-size]} {text}")
            if later and later[0][1:] == reg[1:]:
                raise Refused('the base is loaded')
            self.store(reg, own)
        else:
            size = STORES[op] or self.bits(reg)
            self.write(reg, size, text)
        if later:
            self.move(*later)

    def write(self, reg, size, text):
        own, home = self.place(reg)
        if own:
            self.put(f'mov {SIZE[size]} {text}, {self.name(own, size)}')
        elif home is None:
            self.put(f'mov {SIZE[size]} {text}, 0')
        else:
            if 'r11' in text:
                self.put(f'lea rax, {text}')
                text = '[rax]'
            self.put(f"mov {self.name('r11', max(size, 32))}, {SIZE[max(size, 32)]} [rip + {home}]", f"mov {SIZE[size]} {text}, {self.name('r11', size)}")

    def pair(self, first, second, where, after):
        """The address of a pair, and of its second half. The way back is on the stack already."""
        size = 16 if first.startswith('q') else self.bits(first) // 8
        text, later = self.address(where, after)
        m = re.fullmatch(r'\[(\w+)(?: ([+-]) (\d+))?\]', text)
        if not m:
            raise Refused('a pair at an index')
        offset = int((m[2] or '+') + (m[3] or '0')) + size
        return text, f'[{m[1]} + {offset}]'.replace('+ -', '- '), later

    def op_stp(self, first, second, where, after=None):
        if 'x30' in (first, second):
            return self.save_frame(first, second, where, after)
        one, two, later = self.pair(first, second, where, after)
        if first.startswith('q'):
            self.v_memory(False, 'v' + first[1:], one)
            self.v_memory(False, 'v' + second[1:], two)
        else:
            self.write(first, self.bits(first), one)
            self.write(second, self.bits(second), two)
        if later:
            self.move(*later)

    def op_ldp(self, first, second, where, after=None):
        if 'x30' in (first, second):
            return self.leave_frame(first, second, where, after)
        one, two, later = self.pair(first, second, where, after)
        if first.startswith('q'):
            self.v_memory(True, 'v' + first[1:], one)
            self.v_memory(True, 'v' + second[1:], two)
        else:
            base = re.match(r'\[(\w+)', one)[1]
            todo = [(first, one), (second, two)]
            if self.place(first)[0] == base:
                todo.reverse()
            for reg, text in todo:
                bits, own = self.bits(reg), self.place(reg)[0] or 'r11'
                self.put(f'mov {self.name(own, bits)}, {SIZE[bits]} {text}')
                self.store(reg, own)
        if later:
            self.move(*later)

    def save_frame(self, first, second, where, after):
        m = re.fullmatch(r'\[sp(?:, #-(\d+)\]!|\])', where)
        if (first, second) != ('x29', 'x30') or not m or after:
            raise Refused('a frame begins with stp x29, x30')
        if m[1]:
            if int(m[1]) % 16:
                raise Refused('a frame is a multiple of 16')
            self.put(f'sub rsp, {int(m[1]) + 8}')
        elif not re.match(r'sub\s+sp', self.lines[self.now.index - 1].text):
            raise Refused('x30 is saved, and sp did not move just before')
        if self.reads_x29:
            self.put(f"mov rax, {self.rm('x29')}", 'mov qword ptr [rsp], rax')

    def leave_frame(self, first, second, where, after):
        if (first, second) != ('x29', 'x30') or where != '[sp]':
            raise Refused('a frame ends with ldp x29, x30, [sp]')
        if self.reads_x29:
            self.put('mov rax, qword ptr [rsp]', f"mov {self.rm('x29')}, rax")
        if after:
            size = number(after) + 8
            self.put(f'lea rsp, [rsp + {size}]' if self.now.keep else f'add rsp, {size}')
        elif not re.match(r'add\s+sp', self.lines[self.now.index + 1].text):
            raise Refused('x30 is read back, and sp does not move just after')

    # ---------------------------------------------------------------- vectors
    def v_place(self, word):
        n = int(re.match(r'v(\d+)', word)[1])
        if n in VECTORS:
            return VECTORS[n], None
        if 8 <= n < 16:
            raise Refused('v8-v15 belong to the caller')
        self.v_homes.add(n)
        return None, f'xmmword ptr [rip + .Lvhome+{16 * n}]'

    def v_rm(self, word):
        reg, home = self.v_place(word)
        return reg or home

    def v_use(self, word, own):
        reg, home = self.v_place(word)
        if home:
            self.put(f'vmovdqa {own}, {home}')
        return reg or own

    def v_make(self, to, *steps):
        """steps have {d} for the result, xmm15 if it lives in memory."""
        reg, home = self.v_place(to)
        self.put(*[step.replace('{d}', reg or 'xmm15') for step in steps])
        if home:
            self.put(f'vmovdqa {home}, xmm15')

    def bytes16(self, values):
        key = tuple(values)
        return f"xmmword ptr [rip + {self.pool.setdefault(key, f'.Lq{len(self.pool)}')}]"

    @staticmethod
    def shape(*words):
        return ' '.join(word.partition('.')[2] for word in words)

    def v_memory(self, load, reg, text):
        own, home = self.v_place(reg)
        if load:
            self.v_make(reg, f'vmovdqu {{d}}, xmmword ptr {text}')
        else:
            self.put(f'vmovdqu xmmword ptr {text}, {self.v_use(reg, "xmm15")}')

    def v_move(self, to, source):
        if self.shape(to, source) != '16b 16b':
            raise Refused('a move of a part')
        if self.v_place(to)[0]:
            self.put(f'vmovdqa {self.v_rm(to)}, {self.v_rm(source)}')
        else:
            self.put(f'vmovdqa {self.v_rm(to)}, {self.v_use(source, "xmm15")}')

    def v_three(self, op, to, first, second):
        word = {('orr', '16b 16b 16b'): 'vpor', ('and', '16b 16b 16b'): 'vpand', ('eor', '16b 16b 16b'): 'vpxor', ('add', '4s 4s 4s'): 'vpaddd',
                ('add', '16b 16b 16b'): 'vpaddb', ('sub', '16b 16b 16b'): 'vpsubb', ('add', '2d 2d 2d'): 'vpaddq'}.get((op, self.shape(to, first, second)))
        if op == 'bic' and self.shape(to, first, second) == '16b 16b 16b':   # n and not m
            return self.v_make(to, f'vpandn {{d}}, {self.v_use(second, "xmm14")}, {self.v_rm(first)}')
        if not word:
            raise Refused('a vector form')
        self.v_make(to, f'{word} {{d}}, {self.v_use(first, "xmm14")}, {self.v_rm(second)}')

    def both(self, to, first, second, word, shape='16b 16b 16b'):
        if self.shape(to, first, second) != shape:
            raise Refused('a vector form')
        self.v_make(to, f'{word} {{d}}, {self.v_use(first, "xmm14")}, {self.v_rm(second)}')

    def op_cmeq(self, to, first, second):
        if second == '#0':
            self.put('vpxor xmm14, xmm14, xmm14')
            return self.v_make(to, f'vpcmpeqb {{d}}, xmm14, {self.v_rm(first)}')
        self.both(to, first, second, 'vpcmpeqb')

    def op_uqsub(self, to, first, second):
        self.both(to, first, second, 'vpsubusb')

    def op_umin(self, to, first, second):
        self.both(to, first, second, 'vpminub')

    def op_umax(self, to, first, second):
        self.both(to, first, second, 'vpmaxub')

    def op_zip1(self, to, first, second):
        self.both(to, first, second, 'vpunpcklbw')

    def op_zip2(self, to, first, second):
        self.both(to, first, second, 'vpunpckhbw')

    def op_cmhi(self, to, first, second):
        """first > second: what is left of the difference isn't 0."""
        if self.shape(to, first, second) != '16b 16b 16b':
            raise Refused('a vector form')
        self.put(f'vpsubusb xmm14, {self.v_use(first, "xmm14")}, {self.v_rm(second)}', 'vpxor xmm15, xmm15, xmm15', 'vpcmpeqb xmm14, xmm14, xmm15',
                 'vpcmpeqb xmm15, xmm15, xmm15')
        self.v_make(to, 'vpxor {d}, xmm14, xmm15')

    def op_cmhs(self, to, first, second):
        if self.shape(to, first, second) != '16b 16b 16b':
            raise Refused('a vector form')
        self.put(f'vpsubusb xmm14, {self.v_use(second, "xmm14")}, {self.v_rm(first)}', 'vpxor xmm15, xmm15, xmm15')
        self.v_make(to, 'vpcmpeqb {d}, xmm14, xmm15')

    def op_cmtst(self, to, first, second):
        if self.shape(to, first, second) != '16b 16b 16b':
            raise Refused('a vector form')
        self.put(f'vpand xmm14, {self.v_use(first, "xmm14")}, {self.v_rm(second)}', 'vpxor xmm15, xmm15, xmm15', 'vpcmpeqb xmm14, xmm14, xmm15',
                 'vpcmpeqb xmm15, xmm15, xmm15')
        self.v_make(to, 'vpxor {d}, xmm14, xmm15')

    def op_cmlt(self, to, first, zero):
        if zero != '#0' or self.shape(to, first) != '16b 16b':
            raise Refused('a vector form')
        self.put('vpxor xmm14, xmm14, xmm14')
        self.v_make(to, f'vpcmpgtb {{d}}, xmm14, {self.v_rm(first)}')

    def op_ushr(self, to, first, count):
        if self.shape(to, first) != '16b 16b':
            raise Refused('a vector form')
        self.v_make(to, f'vpsrlw {{d}}, {self.v_use(first, "xmm14")}, {number(count)}', f'vpand {{d}}, {{d}}, {self.bytes16([0xff >> number(count)] * 16)}')

    def op_shl(self, to, first, count):
        if self.shape(to, first) != '16b 16b':
            raise Refused('a vector form')
        self.v_make(to, f'vpsllw {{d}}, {self.v_use(first, "xmm14")}, {number(count)}', f'vpand {{d}}, {{d}}, {self.bytes16([0xff << number(count) & 0xff] * 16)}')

    def op_shrn(self, to, first, count):
        if self.shape(to, first) != '8b 8h':
            raise Refused('a vector form')
        self.put(f'vpsrlw xmm14, {self.v_use(first, "xmm14")}, {number(count)}', f'vpand xmm14, xmm14, {self.bytes16([255, 0] * 8)}', 'vpxor xmm15, xmm15, xmm15')
        self.v_make(to, 'vpackuswb {d}, xmm14, xmm15')

    def op_umaxp(self, to, first, second):
        """The larger of each two neighbours: first's in the lower half."""
        if self.shape(to, first, second) != '16b 16b 16b':
            raise Refused('a vector form')
        low = self.bytes16([255, 0] * 8)
        self.put(f'vpsrlw xmm14, {self.v_use(first, "xmm14")}, 8', f'vpmaxub xmm14, xmm14, {self.v_rm(first)}', f'vpand xmm14, xmm14, {low}')
        if first == second:
            return self.v_make(to, 'vpackuswb {d}, xmm14, xmm14')
        self.put(f'vpsrlw xmm15, {self.v_use(second, "xmm15")}, 8', f'vpmaxub xmm15, xmm15, {self.v_rm(second)}', f'vpand xmm15, xmm15, {low}')
        self.v_make(to, 'vpackuswb {d}, xmm14, xmm15')

    def op_tbl(self, to, table, index):
        """An index of 16 and more gives 0: such a byte gets its top bit from the addition that stops at 255."""
        inside = table.strip('{} ')
        if ',' in inside or self.shape(to, inside, index) != '16b 16b 16b':
            raise Refused('a vector form')
        self.put(f'vmovdqa xmm14, {self.v_rm(index)}', f'vpaddusb xmm14, xmm14, {self.bytes16([0x70] * 16)}')
        self.v_make(to, f'vpshufb {{d}}, {self.v_use(inside, "xmm15")}, xmm14')

    def op_ext(self, to, first, second, count):
        if self.shape(to, first, second) != '16b 16b 16b':
            raise Refused('a vector form')
        self.v_make(to, f'vpalignr {{d}}, {self.v_use(second, "xmm14")}, {self.v_rm(first)}, {number(count)}')

    def op_rev32(self, to, first):
        if self.shape(to, first) != '16b 16b':
            raise Refused('a vector form')
        self.v_make(to, f'vpshufb {{d}}, {self.v_use(first, "xmm14")}, {self.bytes16([3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12])}')

    def op_rev64(self, to, first):
        if self.shape(to, first) != '16b 16b':
            raise Refused('a vector form')
        self.v_make(to, f'vpshufb {{d}}, {self.v_use(first, "xmm14")}, {self.bytes16([7, 6, 5, 4, 3, 2, 1, 0, 15, 14, 13, 12, 11, 10, 9, 8])}')

    def op_movi(self, to, value):
        n = number(value)
        if self.shape(to) != '16b' and not (n == 0 and self.shape(to) in ('2d', '4s', '8h')):
            raise Refused('a vector form')
        self.v_make(to, f'vmovdqa {{d}}, {self.bytes16([n & 255] * 16)}' if n else 'vpxor {d}, {d}, {d}')

    def op_dup(self, to, source):
        if self.shape(to) != '16b' or source[0] != 'w':
            raise Refused('a vector form')
        reg, home = self.place(source)
        if home:
            self.v_make(to, f'vpbroadcastb {{d}}, byte ptr [rip + {home}]')
        elif reg:
            self.v_make(to, f'vmovd {{d}}, {self.name(reg, 32)}', 'vpbroadcastb {d}, {d}')
        else:
            self.v_make(to, 'vpxor {d}, {d}, {d}')

    def op_fmov(self, to, source):
        if to[0] == 'x' and source[0] == 'd':
            own = self.target(to)
            self.put(f"vmovq {own}, {self.v_use('v' + source[1:], 'xmm15')}")
            return self.store(to, own)
        if to[0] == 'd' and source[0] == 'x':
            return self.v_make('v' + to[1:], f'vmovq {{d}}, {self.use(source, "rax")}')
        raise Refused('a vector form')


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    mac = '--mac' in sys.argv[3:]
    win = '--win' in sys.argv[3:]
    with open(sys.argv[1], encoding='utf-8') as file:
        text = file.read()
    try:
        out = Module(text, mac, win).run()
    except Refused as why:
        sys.exit(f'error: {sys.argv[1]}: {why}')
    with open(sys.argv[2], 'w', encoding='utf-8') as file:
        file.write(out)


if __name__ == '__main__':
    main()
