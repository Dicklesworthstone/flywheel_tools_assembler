#!/usr/bin/env python3
"""check_bytes.py: proves that each proved kernel in out/linux-x64/br has the exact bytes of Rattle's verdict executable.

Usage:
    python3 -I br/proofs/check_bytes.py --verdict PATH [--br PATH] [--sym PATH] [--kernel NAME[=VERDICT_SYM]]... [--json]

Reads ELF64 .symtab/.strtab directly (no external tools required). For each requested kernel (default: k_line):
  1. Extracts the exact raw machine-code bytes [st_value .. st_value + st_size) from the unstripped port binary (--sym,
     default br/out/linux-x64/br.sym) and verifies the shipped stripped binary (--br, default br/out/linux-x64/br) holds
     the exact same bytes at the same file offset.
  2. Extracts the exact raw machine-code bytes of the proved `asm fn` from Rattle's verdict executable (--verdict).
  3. Fails (exit 1) if any kernel is missing, ambiguous, empty, out of bounds, differs between br.sym and br, or differs
     by even a single byte from the verdict executable.

Exit codes: 0 all requested kernels match byte-for-byte; 1 mismatch or missing symbol; 2 usage/file error.
"""
import argparse
import hashlib
import json
import pathlib
import re
import shutil
import struct
import subprocess
import sys

ELF_MAGIC = b"\x7fELF"
ELFCLASS64 = 2
ELFDATA2LSB = 1
SHT_SYMTAB = 2
STT_FUNC = 2
STT_NOTYPE = 0


def parse_elf64(path: pathlib.Path):
    data = path.read_bytes()
    if len(data) < 64 or data[:4] != ELF_MAGIC or data[4] != ELFCLASS64 or data[5] != ELFDATA2LSB:
        raise ValueError(f"{path}: not a 64-bit little-endian ELF executable")
    e_shoff = struct.unpack_from("<Q", data, 40)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 58)
    if e_shoff == 0 or e_shnum == 0:
        raise ValueError(f"{path}: missing section header table")
    sections = []
    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        sh_name, sh_type, sh_flags, sh_addr, sh_offset, sh_size, sh_link, sh_info, sh_addralign, sh_entsize = (
            struct.unpack_from("<IIQQQQIIQQ", data, off)
        )
        sections.append({
            "index": i, "name_off": sh_name, "type": sh_type, "flags": sh_flags,
            "addr": sh_addr, "offset": sh_offset, "size": sh_size, "link": sh_link,
            "entsize": sh_entsize,
        })
    shstr = sections[e_shstrndx]
    shstr_bytes = data[shstr["offset"]:shstr["offset"] + shstr["size"]]
    for sec in sections:
        end = shstr_bytes.find(b"\x00", sec["name_off"])
        sec["name"] = shstr_bytes[sec["name_off"]:end].decode("utf-8", errors="replace") if end >= 0 else ""

    symtab = next((s for s in sections if s["type"] == SHT_SYMTAB), None)
    if symtab is None:
        raise ValueError(f"{path}: no .symtab section (binary is stripped; pass --sym for unstripped symbols)")
    strtab = sections[symtab["link"]]
    str_bytes = data[strtab["offset"]:strtab["offset"] + strtab["size"]]
    entsize = symtab["entsize"] or 24
    count = symtab["size"] // entsize

    symbols = []
    for i in range(count):
        off = symtab["offset"] + i * entsize
        st_name, st_info, st_other, st_shndx, st_value, st_size = struct.unpack_from("<IBBHQQ", data, off)
        if st_name == 0 or st_shndx == 0 or st_shndx >= len(sections):
            continue
        end = str_bytes.find(b"\x00", st_name)
        name = str_bytes[st_name:end].decode("utf-8", errors="replace") if end >= 0 else ""
        st_type = st_info & 0x0F
        sec = sections[st_shndx]
        if st_value < sec["addr"] or st_size == 0:
            continue
        file_off = sec["offset"] + (st_value - sec["addr"])
        if file_off + st_size > len(data):
            continue
        symbols.append({
            "name": name, "type": st_type, "section": sec["name"],
            "addr": st_value, "size": st_size, "file_off": file_off,
        })
    return data, sections, symbols


def find_symbol(symbols, name: str, allow_mangled: bool):
    exact = [s for s in symbols if s["name"] == name and s["type"] in (STT_FUNC, STT_NOTYPE)]
    if len(exact) == 1:
        return exact[0], None
    if len(exact) > 1:
        return None, f"ambiguous exact symbol {name!r}: {[s['name'] for s in exact]}"
    if not allow_mangled:
        return None, f"symbol {name!r} not found"
    # Prefer Rattle asm-fn body symbol (e.g. kernels::k_line::asm-code) over wrapper jump thunks
    asm_pat = re.compile(rf"(?:^|::){re.escape(name)}::asm-code$")
    asm_cands = [s for s in symbols if s["type"] in (STT_FUNC, STT_NOTYPE) and asm_pat.search(s["name"])]
    if len(asm_cands) == 1:
        return asm_cands[0], None
    # Match Rattle/Rust/C++ mangled tails such as ...__k_line, ...::k_line, _ZN...6k_line17h...E, or .k_line
    pat = re.compile(rf"(?:^|[:._$]){re.escape(name)}(?:$|[^A-Za-z0-9_]|17h[0-9a-f]+E$)")
    cands = [s for s in symbols if s["type"] in (STT_FUNC, STT_NOTYPE) and pat.search(s["name"])]
    # Prefer FUNC over NOTYPE if both exist
    funcs = [s for s in cands if s["type"] == STT_FUNC]
    if len(funcs) == 1:
        return funcs[0], None
    if len(cands) == 1:
        return cands[0], None
    if not cands:
        return None, f"no symbol matching {name!r}"
    return None, f"ambiguous symbol matching {name!r}: {[s['name'] for s in cands[:8]]}"


def disasm_snippet(path: pathlib.Path, sym_name: str, addr: int, size: int) -> str:
    tool = shutil.which("llvm-objdump") or shutil.which("objdump")
    if not tool:
        return ""
    cmd = [tool, "-d", f"--start-address=0x{addr:x}", f"--stop-address=0x{addr + size:x}", str(path)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else ""


def main():
    here = pathlib.Path(__file__).resolve().parent
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--verdict", type=pathlib.Path, required=True, help="Rattle verdict ELF executable")
    ap.add_argument("--br", type=pathlib.Path, default=here.parent / "out/linux-x64/br", help="shipped stripped linux-x64/br")
    ap.add_argument("--sym", type=pathlib.Path, default=None, help="unstripped linux-x64/br.sym (default: <br>.sym)")
    ap.add_argument("--kernel", action="append", default=[], help="kernel name, or PORT_NAME=VERDICT_NAME (repeatable; default: k_line)")
    ap.add_argument("--no-stripped-check", action="store_true", help="skip verifying bytes inside the stripped --br binary")
    ap.add_argument("--disasm", action="store_true", help="show disassembly on mismatch")
    ap.add_argument("--json", action="store_true", help="print machine-readable JSON summary")
    args = ap.parse_args()

    sym_path = args.sym if args.sym is not None else args.br.with_name(args.br.name + ".sym")
    if args.br.name.endswith(".sym") and args.sym is None:
        sym_path = args.br
        args.br = args.br.with_name(args.br.name[:-4])
    kernels = args.kernel or ["k_line", "k_plain", "k_ascii"]

    try:
        sym_data, _, sym_list = parse_elf64(sym_path)
        verdict_data, _, verdict_syms = parse_elf64(args.verdict)
        stripped_data = None
        if not args.no_stripped_check:
            if not args.br.is_file():
                raise ValueError(f"{args.br}: stripped binary not found (pass --no-stripped-check to skip)")
            stripped_data = args.br.read_bytes()
    except (OSError, ValueError) as exc:
        print(f"check_bytes.py: error: {exc}", file=sys.stderr)
        return 2

    results = []
    ok = True
    for spec in kernels:
        port_name, verdict_name = spec.split("=", 1) if "=" in spec else (spec, spec)
        ps, perr = find_symbol(sym_list, port_name, allow_mangled=False)
        vs, verr = find_symbol(verdict_syms, verdict_name, allow_mangled=(port_name == verdict_name))
        entry = {"kernel": port_name, "verdict_query": verdict_name, "match": False}
        if perr or verr:
            ok = False
            entry["error"] = "; ".join(e for e in (perr, verr) if e)
            results.append(entry)
            if not args.json:
                print(f"FAIL  {port_name}: {entry['error']}")
            continue

        pbytes = sym_data[ps["file_off"]:ps["file_off"] + ps["size"]]
        vbytes = verdict_data[vs["file_off"]:vs["file_off"] + vs["size"]]
        entry.update({
            "port_sym": ps["name"], "port_addr": hex(ps["addr"]), "port_size": len(pbytes),
            "port_sha256": hashlib.sha256(pbytes).hexdigest(),
            "verdict_sym": vs["name"], "verdict_addr": hex(vs["addr"]), "verdict_size": len(vbytes),
            "verdict_sha256": hashlib.sha256(vbytes).hexdigest(),
        })
        if stripped_data is not None:
            sbytes = stripped_data[ps["file_off"]:ps["file_off"] + ps["size"]]
            entry["stripped_matches_sym"] = (sbytes == pbytes)
            if sbytes != pbytes:
                ok = False
                entry["error"] = f"stripped {args.br} differs from {sym_path} at file offset 0x{ps['file_off']:x}"
                results.append(entry)
                if not args.json:
                    print(f"FAIL  {port_name}: {entry['error']}")
                continue

        if pbytes == vbytes:
            entry["match"] = True
            results.append(entry)
            if not args.json:
                print(f"MATCH {port_name}: {len(pbytes)} bytes sha256={entry['port_sha256']} (verdict sym: {vs['name']})")
        else:
            ok = False
            diff_at = next((i for i, (a, b) in enumerate(zip(pbytes, vbytes)) if a != b), min(len(pbytes), len(vbytes)))
            entry["first_diff_offset"] = diff_at
            entry["port_hex"] = pbytes.hex()
            entry["verdict_hex"] = vbytes.hex()
            results.append(entry)
            if not args.json:
                print(f"FAIL  {port_name}: bytes differ at offset {diff_at} (port {len(pbytes)}B sha256={entry['port_sha256'][:16]}.., "
                      f"verdict {len(vbytes)}B sha256={entry['verdict_sha256'][:16]}..)")
                print(f"  port   : {pbytes.hex()}")
                print(f"  verdict: {vbytes.hex()}")
                if args.disasm:
                    pd = disasm_snippet(sym_path, ps["name"], ps["addr"], ps["size"])
                    vd = disasm_snippet(args.verdict, vs["name"], vs["addr"], vs["size"])
                    if pd:
                        print("  --- port disasm ---\n" + pd)
                    if vd:
                        print("  --- verdict disasm ---\n" + vd)

    if args.json:
        print(json.dumps({"verdict": "PASS" if ok else "FAIL", "results": results}))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
