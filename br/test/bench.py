#!/usr/bin/env python3
"""bench.py ASM BR FOLDER [--runs N] [--cpu] COMMAND..: times both programs in FOLDER, taking turns, and prints one line for each command.

A command is one argument, such as "list --json". Both have to give the same status, stdout and stderr in this very call, and the
assembly has to answer itself (BR_ASM_NO_FALLBACK=1), or the command isn't timed and the exit status is 1. The output goes to /dev/null
while the clock runs. The time is that of the whole process as its parent sees it, or with --cpu the processor time it used, which
says more on a machine that is busy with other work. PEAK is the most memory that a run of either had."""
import argparse
import os
import statistics
import subprocess
import sys
import time

options = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
options.add_argument('asm')
options.add_argument('br')
options.add_argument('folder')
options.add_argument('commands', nargs='+')
options.add_argument('--runs', type=int, default=15)
options.add_argument('--cpu', action='store_true')
given = options.parse_args()
asm, br = os.path.abspath(given.asm), given.br if '/' not in given.br else os.path.abspath(given.br)
surroundings = dict(os.environ, BR_ASM_NO_FALLBACK='1')
nothing = os.open(os.devnull, os.O_RDWR)
os.chdir(given.folder)
MAXRSS = 1 if sys.platform == 'darwin' else 1024


def run(program, words):
    """Milliseconds, and the most memory in bytes."""
    start = time.perf_counter_ns()
    pid = os.posix_spawnp(program, [program, *words], surroundings, file_actions=[(os.POSIX_SPAWN_DUP2, nothing, 1)])
    _, _, used = os.wait4(pid, 0)
    wall = (time.perf_counter_ns() - start) / 1e6
    return (used.ru_utime + used.ru_stime) * 1e3 if given.cpu else wall, used.ru_maxrss * MAXRSS


failed = False
for command in given.commands:
    words = command.split()
    a, b = (subprocess.run([program, *words], env=surroundings, capture_output=True) for program in (asm, br))
    if (a.returncode, a.stdout, a.stderr) != (b.returncode, b.stdout, b.stderr):
        print(f'{command}: NOT TIMED, ' + ('not native' if a.returncode == 97 else 'the answers differ'))
        failed = True
        continue
    times = [[], []]
    peaks = [0, 0]
    for round_ in range(given.runs + 1):
        for which in ((0, 1) if round_ % 2 else (1, 0)):
            took, peak = run((asm, br)[which], words)
            if round_:
                times[which].append(took)
                peaks[which] = max(peaks[which], peak)
    low, mid = [min(t) for t in times], [statistics.median(t) for t in times]
    print(f'{command[:34]:34} {len(a.stdout):9,} bytes  asm {low[0]:8.2f} / {mid[0]:8.2f} ms  br {low[1]:8.2f} / {mid[1]:8.2f} ms  '
          f'{low[1] / low[0]:6.1f}x / {mid[1] / mid[0]:6.1f}x  peak {peaks[0] / 1e6:6.1f} and {peaks[1] / 1e6:6.1f} MB', flush=True)
print(f'fastest / median of {given.runs} runs each, ' + ('processor time' if given.cpu else 'wall time') + f', load {os.getloadavg()[0]:.0f} on {os.cpu_count()} cores')
sys.exit(failed)
