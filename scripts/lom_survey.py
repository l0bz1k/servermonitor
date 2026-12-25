#!/usr/bin/env python3
"""Read-only survey of an Apple Xserve LOM through ipmitool.

Usage: IPMI_PASSWORD=... lom_survey.py HOST USER OUTDIR
Only Get commands are sent. Apple System Info: netFn 0x36, cmd 0x02 (get).
The password is taken from the environment and never written to disk.
"""
import subprocess, sys, os, time, re
from concurrent.futures import ThreadPoolExecutor

host, user, out = sys.argv[1:4]
os.makedirs(out, exist_ok=True)
BASE = ["ipmitool", "-I", "lanplus", "-H", host, "-U", user, "-E"]

def run(*args, timeout=90):
    t = time.time()
    try:
        p = subprocess.run(BASE + list(args), capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr, time.time() - t
    except subprocess.TimeoutExpired:
        return -1, "", "TIMEOUT", time.time() - t

def raw(param, st, blk):
    rc, o, e, _ = run("raw", "0x36", "0x02", "0x00", hex(param), hex(st), hex(blk), timeout=20)
    if rc:
        m = re.search(r"rsp=0x([0-9a-f]+)", e)
        return None, (m.group(1) if m else e.strip()[-80:])
    return bytes(int(x, 16) for x in o.split()), None

def param(p, st):
    d, err = raw(p, st, 0)
    if d is None:
        return None, err
    total = d[1] | d[2] << 8
    buf = d[3:]
    blk = 1
    while len(buf) < total and blk < 40:
        d, err = raw(p, st, blk)
        if d is None:
            return buf, "partial:" + err
        buf += d[1:]
        blk += 1
    return buf[:total], None

if __name__ == "__main__":
    for name, args in {
        "chassis_status": ["chassis", "status"], "mc_info": ["mc", "info"],
        "sdr_elist_all": ["sdr", "elist", "all"], "sdr_verbose": ["-v", "sdr", "list", "all"],
        "sensor": ["sensor"], "sel_info": ["sel", "info"], "sel_elist": ["sel", "elist"],
        "user_list": ["user", "list", "2"],
    }.items():
        rc, o, e, dt = run(*args)
        open(f"{out}/{name}.txt", "w").write(o)
        open(f"{out}/{name}.stderr.txt", "w").write(e)
        print(f"{host} {name}: rc={rc} {dt:.1f}s {len(o.splitlines())} lines")
        if rc and name == "chassis_status":
            print(e.strip()[-300:]); sys.exit(1)
    lines = []
    for p in [1, 2, 3, 4] + list(range(0xC0, 0xCF)):
        if p == 0xC8:      # System Profiler report: large, fetched separately
            continue
        multi = p in (0xC2, 0xC3, 0xC4, 0xC5, 0xC6, 0xC9, 0xCA)
        for st in range(16 if multi else 1):
            d, err = param(p, st)
            lines.append(f"{p:#04x} {st} {'ERR ' + str(err) if d is None else d.hex()}{' ' + err if d is not None and err else ''}")
            if d is None or not d:
                break
    open(f"{out}/apple_system_info.txt", "w").write("\n".join(lines) + "\n")
    print("\n".join(lines))
