"""fuzz_reader.py: repeatable-seed mutation fuzzer for br's SQLite reader (list --json, show).

Builds a sound database with the reference br binary, then for each round copies the
workspace, mutates 1..8 random bytes in .beads/beads.db, and runs both `list --json`
and `show <id>` (alternating text and `--json`) in the reference br and the port.

The port may exit 97 (NOT_MINE, with zero non-lock workspace changes), but must never
crash, hang, or disagree with br on exit status, stdout, or stderr.
"""
import argparse
import hashlib
import json
import os
import pathlib
import random
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

REC_TS = re.compile(rb"(\.br_recovery/[A-Za-z0-9_.-]+/)?\d{8}T\d{6}Z(?:-[0-9a-f]+)?")


def clean_env(base_env):
    env = {
        "PATH": base_env.get("PATH", "/usr/bin:/bin"),
        "HOME": base_env.get("HOME", "/tmp"),
        "NO_COLOR": "1",
        "TERM": "dumb",
    }
    if "TMPDIR" in base_env:
        env["TMPDIR"] = base_env["TMPDIR"]
    return env


def run_cmd(binary, args, cwd, env, timeout):
    try:
        proc = subprocess.run(
            [str(binary), *args],
            cwd=str(cwd),
            env=env,
            capture_output=True,
            timeout=timeout,
        )
        return proc.returncode, proc.stdout, proc.stderr, False
    except subprocess.TimeoutExpired:
        return None, b"", b"", True


def snapshot_ws(root):
    """Non-lock file snapshot (path -> (kind, size, sha256)) to detect writes before NOT_MINE."""
    snap = {}
    root = pathlib.Path(root)
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for name in sorted(filenames):
            if name.endswith(".lock"):
                continue
            full = pathlib.Path(dirpath, name)
            rel = str(full.relative_to(root))
            if full.is_symlink():
                snap[rel] = ("link", 0, os.readlink(full))
            elif full.is_file():
                data = full.read_bytes()
                snap[rel] = ("file", len(data), hashlib.sha256(data).hexdigest())
    return snap


def normalize(blob, ws_path):
    """Mask temporary workspace paths and recovery timestamps for fair comparison."""
    ws_real = str(pathlib.Path(ws_path).resolve()).encode()
    ws_raw = str(ws_path).encode()
    out = blob.replace(ws_real, b"<WS>").replace(ws_raw, b"<WS>")
    # On macOS /var/folders vs /private/var/folders
    if ws_real.startswith(b"/private"):
        out = out.replace(ws_real[len(b"/private"):], b"<WS>")
    out = REC_TS.sub(b"<REC_TS>", out)
    return out


def build_base_workspace(ref_br, base_dir, env):
    """Build a sound multi-issue database with labels, deps, comments, and a closed issue."""
    base_dir.mkdir(parents=True, exist_ok=True)
    steps = [
        ["init", "--prefix", "fz"],
    ]
    for args in steps:
        rc, out, err, to = run_cmd(ref_br, args, base_dir, env, 15)
        if to or rc != 0:
            raise RuntimeError(f"ref br {args} failed: rc={rc} err={err!r}")

    def create_issue(args):
        rc, out, err, to = run_cmd(ref_br, [*args, "--json"], base_dir, env, 15)
        if to or rc != 0:
            raise RuntimeError(f"ref br create {args} failed: rc={rc} err={err!r}")
        return json.loads(out.decode())["id"]

    id1 = create_issue(["create", "Alpha task", "-p", "1", "-t", "task", "-d", "First description"])
    id2 = create_issue(["create", "Beta bug", "-p", "2", "-t", "bug", "-d", "Second description", "--assignee", "alice"])
    id3 = create_issue(["create", "Gamma epic", "-p", "0", "-t", "epic"])

    follow = [
        ["label", "add", id1, "backend"],
        ["label", "add", id1, "urgent"],
        ["label", "add", id2, "frontend"],
        ["dep", "add", id2, id1],
        ["comments", "add", id1, "First comment on alpha"],
        ["comments", "add", id1, "Second comment on alpha"],
        ["close", id3, "--reason", "Completed"],
        ["sync", "--flush-only"],
    ]
    for args in follow:
        rc, out, err, to = run_cmd(ref_br, args, base_dir, env, 15)
        if to or rc != 0:
            raise RuntimeError(f"ref br {args} failed: rc={rc} err={err!r}")

    # Verify both binaries agree on the clean base database before fuzzing.
    return id1, id2, id3


def collect_mutation_targets(db_bytes, page_size=4096):
    """Collect active page headers/cell-pointer regions and non-zero payload offsets."""
    n_pages = len(db_bytes) // page_size
    active_pages = []
    hdr_offsets = []
    live_offsets = []
    for p in range(n_pages):
        base = p * page_size
        chunk = db_bytes[base : base + page_size]
        if not any(chunk):
            continue
        active_pages.append(p)
        hdr_start = 100 if p == 0 else 0
        hdr_end = min(hdr_start + 64, page_size)
        for off in range(base + hdr_start, base + hdr_end):
            hdr_offsets.append(off)
        for idx, b in enumerate(chunk):
            if b != 0 and (p > 0 or idx >= 100):
                live_offsets.append(base + idx)
    return active_pages, hdr_offsets, live_offsets


def choose_mutations(rng, db_len, hdr_offsets, live_offsets):
    """Choose 1..8 (offset, new_byte) mutations weighted across header, page headers, live payloads, and full file."""
    count = rng.randint(1, 8)
    muts = []
    for _ in range(count):
        bucket = rng.random()
        if bucket < 0.25:
            off = rng.randrange(0, min(100, db_len))
        elif bucket < 0.60 and hdr_offsets:
            off = rng.choice(hdr_offsets)
        elif bucket < 0.90 and live_offsets:
            off = rng.choice(live_offsets)
        else:
            off = rng.randrange(0, db_len)
        val = rng.randrange(0, 256)
        muts.append((off, val))
    return muts


def copy_base(base_files, dst):
    dst_beads = dst / ".beads"
    dst_beads.mkdir(parents=True, exist_ok=True)
    for rel, data in base_files:
        p = dst / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data)


def main():
    here = pathlib.Path(__file__).resolve().parent
    default_br = here.parent / "out" / "mac-arm64" / "br"
    default_ref = pathlib.Path(os.path.expanduser("~/.local/bin/br"))

    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--seed", type=int, default=20261227)
    ap.add_argument("--rounds", type=int, default=2000)
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--timeout", type=float, default=10.0)
    ap.add_argument("--br", type=pathlib.Path, default=default_br)
    ap.add_argument("--ref", type=pathlib.Path, default=default_ref)
    ap.add_argument("--tmp", type=pathlib.Path, default=pathlib.Path(tempfile.gettempdir()) / "br_fuzz_reader")
    ap.add_argument("--max-failures", type=int, default=10)
    args = ap.parse_args()

    port_br = args.br.resolve()
    ref_br = args.ref.resolve()
    if not port_br.is_file():
        sys.exit(f"error: port binary not found: {port_br}")
    if not ref_br.is_file():
        sys.exit(f"error: reference binary not found: {ref_br}")

    args.tmp.mkdir(parents=True, exist_ok=True)
    env = clean_env(os.environ)

    with tempfile.TemporaryDirectory(prefix="fuzz_", dir=str(args.tmp)) as work_root_s:
        work_root = pathlib.Path(work_root_s)
        base_dir = work_root / "base"
        id1, _id2, _id3 = build_base_workspace(ref_br, base_dir, env)

        # Load clean base files into memory (skipping transient .lock files).
        base_files = []
        db_bytes = b""
        for dirpath, dirnames, filenames in os.walk(base_dir):
            dirnames.sort()
            for name in sorted(filenames):
                if name.endswith(".lock"):
                    continue
                full = pathlib.Path(dirpath, name)
                if full.is_file() and not full.is_symlink():
                    rel = full.relative_to(base_dir)
                    data = full.read_bytes()
                    base_files.append((rel, data))
                    if rel == pathlib.Path(".beads/beads.db"):
                        db_bytes = data

        if len(db_bytes) < 4096:
            sys.exit(f"error: unexpected base db size {len(db_bytes)}")
        active_pages, hdr_offsets, live_offsets = collect_mutation_targets(db_bytes)

        # Pre-generate all round plans deterministically from --seed so --jobs does not affect mutations.
        rng = random.Random(args.seed)
        plans = [
            (r, choose_mutations(rng, len(db_bytes), hdr_offsets, live_offsets))
            for r in range(args.rounds)
        ]

        # Sanity-check clean base agreement before running mutations.
        for cmd in (["list", "--json"], ["show", id1, "--json"], ["show", id1]):
            w_ref = work_root / "clean_ref"
            w_port = work_root / "clean_port"
            copy_base(base_files, w_ref)
            copy_base(base_files, w_port)
            r_rc, r_out, r_err, r_to = run_cmd(ref_br, cmd, w_ref, env, args.timeout)
            p_rc, p_out, p_err, p_to = run_cmd(port_br, cmd, w_port, env, args.timeout)
            shutil.rmtree(w_ref, ignore_errors=True)
            shutil.rmtree(w_port, ignore_errors=True)
            if r_to or p_to or r_rc != 0 or p_rc != 0 or normalize(r_out, w_ref) != normalize(p_out, w_port) or normalize(r_err, w_ref) != normalize(p_err, w_port):
                sys.exit(f"error: clean base mismatch on {cmd}: ref=({r_rc},{r_out[:120]!r},{r_err[:120]!r}) port=({p_rc},{p_out[:120]!r},{p_err[:120]!r})")

        def run_round(plan):
            round_id, muts = plan
            mut_db = bytearray(db_bytes)
            for off, val in muts:
                mut_db[off] = val
            mut_db_bytes = bytes(mut_db)
            mut_files = [
                (rel, mut_db_bytes if rel == pathlib.Path(".beads/beads.db") else data)
                for rel, data in base_files
            ]
            show_cmd = ["show", id1, "--json"] if (round_id % 2 == 0) else ["show", id1]
            cmds = (["list", "--json"], show_cmd)
            stats = {"native": 0, "missing": 0, "failures": []}
            rdir = work_root / f"r{round_id}"
            try:
                for ci, cmd in enumerate(cmds):
                    w_port = rdir / f"p{ci}"
                    copy_base(mut_files, w_port)
                    before = snapshot_ws(w_port)
                    p_rc, p_out, p_err, p_to = run_cmd(port_br, cmd, w_port, env, args.timeout)
                    if p_to:
                        stats["failures"].append((round_id, cmd, muts, "HANG", f"port timed out after {args.timeout}s"))
                        continue
                    if p_rc < 0 or p_rc >= 126:
                        stats["failures"].append((round_id, cmd, muts, "CRASH", f"port exited with signal/status {p_rc}"))
                        continue
                    if p_rc == 97:
                        after = snapshot_ws(w_port)
                        if after != before:
                            stats["failures"].append((round_id, cmd, muts, "TOUCHED", "port modified workspace before exiting 97"))
                        else:
                            stats["missing"] += 1
                        continue
                    # Port answered: run reference br on identical mutated workspace and compare!
                    w_ref = rdir / f"b{ci}"
                    copy_base(mut_files, w_ref)
                    r_rc, r_out, r_err, r_to = run_cmd(ref_br, cmd, w_ref, env, args.timeout)
                    if r_to:
                        stats["failures"].append((round_id, cmd, muts, "REF_HANG", f"ref br timed out after {args.timeout}s"))
                        continue
                    pn_out, rn_out = normalize(p_out, w_port), normalize(r_out, w_ref)
                    pn_err, rn_err = normalize(p_err, w_port), normalize(r_err, w_ref)
                    if p_rc != r_rc or pn_out != rn_out or pn_err != rn_err:
                        detail = (
                            f"rc ref={r_rc} port={p_rc}\n"
                            f"  ref_out={rn_out[:240]!r}\n"
                            f"  prt_out={pn_out[:240]!r}\n"
                            f"  ref_err={rn_err[:240]!r}\n"
                            f"  prt_err={pn_err[:240]!r}"
                        )
                        stats["failures"].append((round_id, cmd, muts, "WRONG", detail))
                    else:
                        stats["native"] += 1
            finally:
                shutil.rmtree(rdir, ignore_errors=True)
            return stats

        total_native = 0
        total_missing = 0
        failures = []
        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            for st in pool.map(run_round, plans):
                total_native += st["native"]
                total_missing += st["missing"]
                failures.extend(st["failures"])

        summary = {
            "seed": args.seed,
            "rounds": args.rounds,
            "checks": args.rounds * 2,
            "native": total_native,
            "missing": total_missing,
            "failures": len(failures),
            "db_bytes": len(db_bytes),
            "active_pages": len(active_pages),
        }
        for round_id, cmd, muts, kind, detail in failures[: args.max_failures]:
            print(f"FAIL [{kind}] round={round_id} cmd={cmd} muts={muts}\n  {detail}")
        print(json.dumps(summary))
        return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
