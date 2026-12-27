"""a2x_test.py make FOLDER [--states N] [--seed N] [--vary N] [--only TEXT] [--raw] | compare ARM X86 TESTS: does tools/a2x.py keep each instruction's meaning?

make      takes every instruction line of the modules (build.sh linux-x64 left them in out/linux-x64/obj/*.arm), but for calls and frames, and
          writes FOLDER/arm and FOLDER/x86, two programs with the same tests: load all registers and a piece of memory, run the line, keep
          everything. Each line runs alone, and between a compare and what reads its flags. Each shape of a line comes again with other
          registers, and what a2x.py knows but no module uses is in EXTRA. FOLDER/states has the random states.
          Then run on a Linux host: qemu-aarch64 FOLDER/arm FOLDER/states > a; FOLDER/x86 FOLDER/states > x
compare   the two outputs, test by test. It names each line that differs. exit: 0 none, 1 some
"""
import argparse
import pathlib
import random
import re
import struct
import subprocess
import sys

BR = pathlib.Path(__file__).resolve().parent.parent
V, MEM, SIZE = 256, 768, 768 + 1024      # the block: x0-x28 at 0, v0-v31, memory
CONDITIONS = {'SUB': 'eq lo hi lt gt mi vs'.split(), 'LOGIC': 'eq ne lt gt mi pl'.split(), 'ADD': 'eq lt gt mi vs hs lo'.split()}
SETTERS = ['cmp x9, x10', 'cmp w1, w20', 'cmp x3, #7', 'cmp w25, w11', 'cmp x25, x26', 'tst x5, x21', 'tst w2, #8', 'cmn x4, #1', 'cmp w9, #0']
SETS = {'cmp': 'SUB', 'subs': 'SUB', 'cmn': 'SUB', 'ccmp': 'SUB', 'tst': 'LOGIC', 'ands': 'LOGIC', 'bics': 'LOGIC', 'adds': 'ADD'}
READS = 'csel csinc csinv csneg cinc cinv cneg cset csetm ccmp'.split()
# What a2x.py knows and no module used on the day this was written. A new handler without a line here or in a module is an error of `make`.
EXTRA = '''cmhi v0.16b, v1.16b, v2.16b|cmhs v3.16b, v1.16b, v2.16b|cmlt v0.16b, v1.16b, #0|cmtst v0.16b, v1.16b, v2.16b|cneg x9, x10, lt|cneg w5, w1, eq
ext v0.16b, v1.16b, v2.16b, #5|ext v0.16b, v0.16b, v3.16b, #15|rev64 v0.16b, v1.16b|ror x9, x10, #13|ror w5, w1, #7|shl v0.16b, v1.16b, #3|sxtb x9, w10|sxtb w5, w1
umax v0.16b, v1.16b, v2.16b|umin v0.16b, v1.16b, v2.16b|umaxp v0.16b, v1.16b, v2.16b|umaxp v3.16b, v3.16b, v3.16b|umulh x9, x10, x1|umulh x5, x5, x2
uqsub v0.16b, v1.16b, v2.16b|uxtb w9, w10|uxtb w5, w1|rbit x9, x10 ; clz x9, x9|rbit w5, w1 ; clz w5, w5|csneg x9, x10, x1, lt|cinv x9, x10, eq
add x9, x10, #a_len+b_len+1|add x5, x20, #a_len+b_len+1|add x20, x20, #b_len+2|sub x9, x10, #a_len+2|cmp x9, #a_len+b_len ; cset x5, hi|add x9, x9, #a_len+7'''
NOT_HERE = {'adr', 'adrp', 'br', 'b', 'bl', 'blr', 'ret', 'nop', 'brk', 'ctz', 'svc', 'movz'}      # jumps, addresses, the pair rbit + clz, and mov
LEFT_OUT = 'bl blr br ret b adrp svc brk nop'.split()
VECTORS = [*range(0, 8, 2), *range(16, 32, 2)]
PAIRS = [*range(0, 18, 2), *range(19, 29, 2)]      # x18 belongs to macOS


def lines_of_modules():
    seen = {}
    for path in sorted((BR / 'out/linux-x64/obj').glob('*.arm')):
        for line in path.read_text().splitlines():
            line = re.sub(r'\s*//.*', '', line).strip().replace('\t', ' ')
            if not line or line.startswith('.') or line.endswith(':') or '=' in line:
                continue
            op = line.split()[0]
            if op in LEFT_OUT or re.search(r'\bx(29|30)\b|:lo12:|_len|\]!|rbit|\[sp\], ', line) or re.search(r'\bsp\b', line.replace('[sp', '[')):
                continue
            if op.startswith(('b.', 'cbz', 'cbnz', 'tbz', 'tbnz')):
                line = re.sub(r'[.\w]+$', '1f', line)
            seen.setdefault(line.replace('[sp', '[x28'), path.stem)
    for line in re.split(r'[|\n]', EXTRA):
        seen.setdefault(line, 'extra')
    known = set(re.findall(r'^    def op_(\w+)', (BR / 'tools/a2x.py').read_text(), re.M)) - NOT_HERE
    missing = known - {op for line in seen for op in re.findall(r'(?:^|; )([a-z]\w*)', line)}
    if missing:
        sys.exit(f'error: a2x.py knows {sorted(missing)}, and no module and no line of EXTRA has them')
    return seen


def varied(lines, count, rng):
    """Each shape of a line with other registers, since a2x.py keeps some in the processor, and some in memory."""
    general, vectors = [n for n in range(29) if n != 18], [*range(8), *range(16, 32)]
    shapes = {}
    for line in lines:
        if line.count('{') == 0 or re.search(r'\{ v\d+\.16b \}', line):
            shapes.setdefault(re.sub(r'\b([xwvqdsbh])\d+\b', r'\1_', line), line)
    for line in shapes.values():
        for _ in range(count):
            few = rng.random() < .4      # so that the same register comes twice
            pool = {'v': rng.sample(vectors, 2 if few else 6), 'x': rng.sample(general, 3 if few else 7)}

            def other(m):
                return m[1] + str(rng.choice(pool['x' if m[1] in 'xw' else 'v']))
            new = ' ; '.join(re.sub(r'\b([xwvqdsbh])\d+\b', other, part) for part in line.split(' ; '))
            if ' ; ' in line:             # the pair needs one register
                one, two = re.findall(r'\b[xw]\d+\b', new)[:2]
                new = re.sub(r'(clz) \S+, \S+', rf'\1 {one}, {one}', new)
            pair = re.match(r'ldp\w* (\w+), (\w+),', new)
            moved = re.search(r'\[x(\d+)\], ', new)       # arm64 has no load into the register that it moves, and no pair of one register
            if not (pair and pair[1] == pair[2] or moved and moved[1] in re.findall(r'\b[xw](\d+)\b', new.split('[')[0])):
                yield new


def prepared(line):
    """What puts an address into the base, and a small number into the index. And what makes the base a plain number again."""
    m = re.search(r'\[(x\d+)(?:, ([xw]\d+)[^\]]*)?\]?', line)
    if not m:
        return [], []
    base, index = m[1], m[2]
    before, after = [f'add {base}, x29, #{MEM + 512}'], [f'sub {base}, {base}, x29']
    offset = re.search(r'\[x\d+, #(-?\d+)\]', line)     # so that the line always meets the same bytes
    far = int(offset[1]) if offset else 0
    for step in (far & 0xfff, far & 0xfff000) if far >= 0 else (far,):
        if step:
            before.append(f'sub {base}, {base}, #{step}' if step > 0 else f'add {base}, {base}, #{-step}')
    if index:
        before.append(f'and x{index[1:]}, x{index[1:]}, #0x1f')
    registers = re.findall(r'\b[xw](\d+)\b', line.split('[')[0])
    if index and index[1:] == base[1:] or line.startswith('st') and base[1:] in registers:
        return None, None    # an address would be kept, and it differs between two programs
    return before, [] if base[1:] in registers else after


def bodies(line, rng):
    """The tests of one line: lists of lines."""
    op = line.split()[0]
    before, after = prepared(line)
    if before is None:
        return
    used = set(re.findall(r'\b[xw](\d+)\b', ' '.join([line, *before])))
    spare = [f'x{n}' for n in (17, 16, 15, 14, 13, 12, 8, 7, 6, 23, 22, 27) if str(n) not in used]
    end = [f'mov {spare[-1]}, #1', 'b 2f', '1:', f'mov {spare[-1]}, #2', '2:'] if line.endswith('1f') else []

    def shown(kind):
        return [f'cset {register}, {condition}' for register, condition in zip(spare, CONDITIONS[kind])]
    if op == 'ccmp':
        yield ['cmp x3, #7', line, *shown('SUB')]
        yield ['cmp w9, w10', line, *shown('SUB')]
    elif op in SETS:
        yield [*before, line, *shown(SETS[op]), *after]
    elif op in READS or op.startswith('b.'):
        for setter in rng.sample(SETTERS, 3):
            condition = line.split()[-1] if op in READS else op[2:]
            if setter.startswith('tst') and condition in ('hi', 'ls', 'hs', 'lo', 'cs', 'cc', 'vs', 'vc'):
                setter = 'cmp x9, x10'
            yield [setter, line, *end]
    else:
        yield [*before, line, *end, *after]
        if op not in ('cbz', 'cbnz', 'tbz', 'tbnz'):
            yield [*before, rng.choice(SETTERS[:5]), line, *shown('SUB'), *after]


MAIN = '''FN(br_main)
stp x29, x30, [sp, #-128]!
stp x19, x20, [sp, #16]
stp x21, x22, [sp, #32]
ADDR x9, SYM(g_ctx)
ldr x9, [x9, #CTX_ARGV]
ldr x0, [x9, #8]
add x1, sp, #48
bl SYM(file_map)
mov x19, #0
1:
ldp x20, x21, [sp, #48]
2:
ADDR x9, SYM(block)
mov x10, #0
3:
ldr x11, [x20, x10]
str x11, [x9, x10]
add x10, x10, #8
cmp x10, #@SIZE
b.ne 3b
stp x19, x20, [sp, #80]
stp x21, x22, [sp, #96]
str x29, [sp, #112]
ADDR x9, tests
ldr x9, [x9, x19, lsl #3]
blr x9
ldr x29, [sp, #112]
ldp x19, x20, [sp, #80]
ldp x21, x22, [sp, #96]
@HASH
ADDR x0, SYM(block)
mov x1, #@KEPT
bl SYM(out_bytes)
add x20, x20, #@SIZE
subs x21, x21, #@SIZE
b.ne 2b
add x19, x19, #1
NUMBER w9, (@COUNT)
cmp x19, x9
b.ne 1b
ADDR x9, SYM(g_ctx)
ldp x1, x2, [x9, #CTX_OUT_PTR]
mov x0, #1
bl SYM(write_all)
mov x0, #0
ldp x21, x22, [sp, #32]
ldp x19, x20, [sp, #16]
ldp x29, x30, [sp], #128
ret
END(br_main)
RELRO
.p2align 3
tests:'''


def program(tests, raw):
    def all_registers(word):
        return ([f'{word}p q{n}, q{n + 1}, [x29, #{V + 16 * n}]' for n in VECTORS] + [f'{word}p x{n}, x{n + 1}, [x29, #{8 * n}]' for n in PAIRS] + ['ret'])
    out = ['#include "asm.h"', '#include "layout.h"', f'BSS_SYM(block, {SIZE}, 6)', 'TEXT']
    for name, length in (('a', 13), ('b', 300)):      # lengths that the assembler works out
        out += [f'{name}_text: .ascii "{name * length}"', f'{name}_len = . - {name}_text']
    out += ['.p2align 4']
    out += ['load:', 'ADDR x29, SYM(block)', *all_registers('ld'), 'keep:', 'ADDR x29, SYM(block)', *all_registers('st')]
    for n, body in enumerate(tests):
        out += [f't{n}:', 'stp x29, x30, [sp, #-16]!', 'bl load', *body, 'bl keep', 'ldp x29, x30, [sp], #16', 'ret']
    for old, new in (('@SIZE', SIZE), ('@COUNT', len(tests)), ('@KEPT', SIZE if raw else 32),
                     ('@HASH', '' if raw else f'ADDR x0, SYM(block)\nmov x1, #{SIZE}\nADDR x2, SYM(block)\nbl SYM(sha256)')):
        if old == '@SIZE':
            text = MAIN
        text = text.replace(old, str(new))
    return '\n'.join([*out, text, *(f'.quad t{n}' for n in range(len(tests))), 'NOTE_STACK']) + '\n'


def state(rng):
    special = [0, 1, 2, 7, 8, 9, 10, 13, 32, 63, 64, 127, 128, 255, 256, 0x7fffffff, 0x80000000, 0xffffffff, 1 << 32, (1 << 63) - 1, 1 << 63, (1 << 64) - 1]
    regs = [rng.choice(special) if rng.random() < .45 else rng.getrandbits(rng.choice([3, 8, 16, 32, 40, 64])) for _ in range(32)]
    for a, b in ((9, 10), (1, 20), (25, 26), (25, 11)):
        if rng.random() < .3:
            regs[a] = regs[b]
    kinds = [range(256), [0, 9, 34, 65, 92, 127, 128, 200, 255], [0, 0, 0, 1, 15, 16]]
    kind = rng.choice(kinds)
    return struct.pack('<32Q', *regs) + bytes(rng.choice(kind) for _ in range(512)) + rng.randbytes(1024)


def make(args):
    rng, folder, llvm = random.Random(args.seed), args.folder, pathlib.Path(args.llvm)
    folder.mkdir(parents=True, exist_ok=True)
    lines = lines_of_modules()
    tests = [body for line in [*lines, *varied(lines, args.vary, rng)] if args.only in line for body in bodies(line, rng)]
    (folder / 'tests').write_text(''.join(' ; '.join(body) + '\n' for body in tests))
    (folder / 'states').write_bytes(b''.join(state(rng) for _ in range(args.states)))
    source = folder / 't.S'
    source.write_text(program(tests, args.raw))
    arm = ['-target', 'aarch64-unknown-linux-gnu', '-march=armv8-a+crypto+crc', f'-I{BR}/include']

    def run(*words):
        subprocess.run([str(word) for word in words], check=True)
    run(llvm / 'clang', *arm, '-c', source, '-o', folder / 'arm.o')
    run(llvm / 'clang', *arm, '-DBR_FOR_X64', '-E', source, '-o', folder / 't.i')
    run(llvm / 'llvm-mc', '-triple', 'aarch64-unknown-linux-gnu', '-mattr=+aes,+sha2,+crc', '-filetype=asm', folder / 't.i', '-o', folder / 't.arm')
    run(sys.executable, '-I', BR / 'tools/a2x.py', folder / 't.arm', folder / 't.s')
    run(llvm / 'clang', '-target', 'x86_64-unknown-linux-gnu', '-march=x86-64-v3', '-c', folder / 't.s', '-o', folder / 'x86.o')
    for name, target in (('arm', 'linux-arm64'), ('x86', 'linux-x64')):
        objects = [path for path in sorted((BR / 'out' / target / 'obj').glob('*.o')) if path.stem in ('rt', 'sha256', 'shablock', 'kern')]
        run(args.lld, '-static', '-nostdlib', '--gc-sections', '--unresolved-symbols=ignore-all', '-z', 'noexecstack', '-o', folder / name,
            folder / f'{name}.o', *objects)
    print(f'{len(tests)} tests, {args.states} states')


def place(at):
    if at < V:
        return f'x{at // 8}'
    return f'v{(at - V) // 16}+{(at - V) % 16}' if at < MEM else f'memory+{at - MEM}'


def compare(args):
    tests, a, x = args.tests.read_text().splitlines(), args.arm.read_bytes(), args.x86.read_bytes()
    if len(a) != len(x) or not a or len(a) % len(tests):
        sys.exit(f'error: {len(a)} and {len(x)} bytes for {len(tests)} tests: one of them ended early')
    each, size, bad = len(a) // len(tests), SIZE if args.raw else 32, 0
    for n, test in enumerate(tests):
        one, two = a[n * each:(n + 1) * each], x[n * each:(n + 1) * each]
        if one == two:
            continue
        bad += 1
        if bad > args.show:
            continue
        first = next(i for i in range(0, each, size) if one[i:i + size] != two[i:i + size])
        p, q = one[first:first + size], two[first:first + size]
        what = ', '.join(f'{place(i)}: {p[i:i + 8][::-1].hex()} {q[i:i + 8][::-1].hex()}' for i in range(0, size, 8) if p[i:i + 8] != q[i:i + 8])
        print(f'state {first // size}: {test}  {what[:300] if args.raw else ""}')
    print(f'{len(tests)} tests, {each // size} states, {bad} differ')
    return 1 if bad else 0


def main():
    options = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    kinds = options.add_subparsers(dest='what', required=True)
    one = kinds.add_parser('make')
    one.add_argument('folder', type=pathlib.Path)
    one.add_argument('--states', type=int, default=40)
    one.add_argument('--seed', type=int, default=1)
    one.add_argument('--vary', type=int, default=6, help='how often each shape of a line comes with other registers')
    one.add_argument('--only', default='')
    one.add_argument('--llvm', default='/opt/homebrew/opt/llvm/bin')
    one.add_argument('--lld', default='ld.lld')
    two = kinds.add_parser('compare')
    for name in ('arm', 'x86', 'tests'):
        two.add_argument(name, type=pathlib.Path)
    two.add_argument('--show', type=int, default=40)
    for kind in (one, two):
        kind.add_argument('--raw', action='store_true', help='whole states, not their hashes: for a few tests')
    args = options.parse_args()
    return make(args) if args.what == 'make' else compare(args)


if __name__ == '__main__':
    sys.exit(main())
