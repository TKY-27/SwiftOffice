#!/usr/bin/env python3
"""Check explicit Z3 models, then compare concrete model results with the package tests."""

from __future__ import annotations

import calendar
from datetime import date, timedelta
from itertools import product
import json
from pathlib import Path
import os
import random
import subprocess
import tempfile

import z3


class ProofFailureError(RuntimeError):
    """Raised when a Z3 counterexample query fails to return unsat."""


def require_unsat(solver: z3.Solver, label: str) -> None:
    """Assert that `solver` finds zero counterexamples (`unsat`)."""
    # Each caller appends its counterexample condition last.
    domain = z3.Solver()
    domain.add(*list(solver.assertions())[:-1])
    if domain.check() != z3.sat:
        raise ProofFailureError(f"{label}: no witness for the input domain")
    result = solver.check()
    if result != z3.unsat:
        detail = solver.model() if result == z3.sat else result
        raise ProofFailureError(f"[FAIL] {label}: expected unsat, got {result} ({detail})")


def choose(condition, yes, no):
    if isinstance(condition, bool):
        return yes if condition else no
    return z3.If(condition, yes, no)


def divide(n, d):
    return n // d if isinstance(n, int) else n / d


def words(alphabet, maximum):
    return ["".join(chars) for n in range(maximum + 1) for chars in product(alphabet, repeat=n)]


def build_reversed_ac(patterns_map: dict[tuple[str, ...], str], alphabet: list[str]):
    """Mirror `TemplateReplacementPlan` reversed trie + failure-link construction."""
    sorted_keys = sorted(k for k in patterns_map if len(k) > 0)
    root = {sym: 0 for sym in alphabet}
    nodes = [{"fail": 0, "direct": -1, "best": -1, "edges": {}}]
    pat_entries: list[tuple[int, str]] = []  # (length, replacement_token)

    for key in sorted_keys:
        pat_idx = len(pat_entries)
        pat_entries.append((len(key), patterns_map[key]))
        last_sym = key[-1]
        node_idx = root[last_sym]
        if node_idx == 0:
            node_idx = len(nodes)
            nodes.append({"fail": 0, "direct": -1, "best": -1, "edges": {}})
            root[last_sym] = node_idx
            nodes[0]["edges"][last_sym] = node_idx
        for pos in range(len(key) - 2, -1, -1):
            sym = key[pos]
            nxt = nodes[node_idx]["edges"].get(sym, -1)
            if nxt < 0:
                nxt = len(nodes)
                nodes.append({"fail": 0, "direct": -1, "best": -1, "edges": {}})
                nodes[node_idx]["edges"][sym] = nxt
            node_idx = nxt
        nodes[node_idx]["direct"] = pat_idx

    queue: list[int] = []
    for child in nodes[0]["edges"].values():
        nodes[child]["fail"] = 0
        nodes[child]["best"] = nodes[child]["direct"]
        queue.append(child)

    head = 0
    while head < len(queue):
        cur = queue[head]
        head += 1
        cur_fail = nodes[cur]["fail"]
        for sym, child in nodes[cur]["edges"].items():
            fb = cur_fail
            while fb > 0 and sym not in nodes[fb]["edges"]:
                fb = nodes[fb]["fail"]
            fail_target = root[sym] if fb == 0 else nodes[fb]["edges"][sym]
            nodes[child]["fail"] = fail_target
            direct = nodes[child]["direct"]
            nodes[child]["best"] = direct if direct >= 0 else nodes[fail_target]["best"]
            queue.append(child)

    step_table: list[dict[str, int]] = []
    for s_idx in range(len(nodes)):
        row: dict[str, int] = {}
        for sym in alphabet:
            st = s_idx
            while st > 0 and sym not in nodes[st]["edges"]:
                st = nodes[st]["fail"]
            row[sym] = nodes[st]["edges"][sym] if st > 0 else root[sym]
        step_table.append(row)

    best_table = [n["best"] for n in nodes]
    return step_table, best_table, pat_entries


def templates(rng):
    suites = [
        ("overlap_abcd", {"ab": 101, "bc": 102, "abcd": 103}),
        ("nested_abcdz", {"ab": 101, "c": 102, "abcdz": 103}),
        ("prefix_aaab", {"a": 101, "aaab": 102}),
        ("chain_ab_bcd", {"ab": 101, "abc": 102, "bc": 103, "bcd": 104}),
        ("self_overlap_aba", {"aba": 101, "abab": 102, "bab": 103}),
    ]
    cases = []
    for name, mapping in suites:
        alphabet = sorted(set("".join(mapping))) + ["!"]
        patterns = {tuple(key): str(token) for key, token in mapping.items()}
        steps, best, entries = build_reversed_ac(patterns, alphabet)
        # At every byte, compare the automaton output with the longest matching literal.
        for length in range(1, 9):
            symbols = [z3.Int(f"s{i}") for i in range(length)]
            solver = z3.Solver()
            solver.add(*[z3.And(x >= 0, x < len(alphabet)) for x in symbols])
            state = z3.IntVal(0)
            errors = []
            for i in reversed(range(length)):
                dest = 0
                for index, row in enumerate(steps):
                    branch = 0
                    for j, char in enumerate(alphabet):
                        branch = z3.If(symbols[i] == j, row[char], branch)
                    dest = z3.If(state == index, branch, dest)
                state = dest
                match = _z3_elem(best, state)
                expected = -1
                for idx, key in sorted(enumerate(sorted(patterns)), key=lambda pair: len(pair[1])):
                    if i + len(key) <= length:
                        hit = z3.And(*[symbols[i+j] == alphabet.index(c) for j, c in enumerate(key)])
                        expected = z3.If(hit, idx, expected)
                errors.append(match != expected)
            solver.add(z3.Or(errors))
            require_unsat(solver, f"{name} length {length}")
        texts = words(alphabet, 3) + ["".join(rng.choices(alphabet, k=rng.randrange(4, 97))) for _ in range(128)]
        for text in texts + list(mapping):
            state = 0
            matches = []
            for char in reversed(text):
                state = steps[state][char]
                matches.append(best[state])
            result = ""
            cursor = count = 0
            while cursor < len(text):
                idx = matches[-cursor-1]
                size, token = entries[idx] if idx >= 0 else (1, text[cursor])
                count += idx >= 0
                result += token
                cursor += size
            cases.append(dict(mapping={k: str(v) for k, v in mapping.items()}, text=text, result=result, count=count))
    return cases


def zip_cases(rng):
    sentinel32 = z3.BitVecVal(0xFFFF_FFFF, 32)
    limit32_64 = z3.BitVecVal(0xFFFF_FFFF, 64)

    # Selective promotion bijectivity: writer -> extra-field buffer -> reader
    s_promo = z3.Solver()
    uncomp64 = z3.BitVec("uncomp64", 64)
    comp64 = z3.BitVec("comp64", 64)
    offset64 = z3.BitVec("offset64", 64)
    force64 = z3.Bool("force64")

    need_u = z3.Or(force64, z3.UGE(uncomp64, limit32_64))
    need_c = z3.Or(force64, z3.UGE(comp64, limit32_64))
    need_o = z3.Or(force64, z3.UGE(offset64, limit32_64))

    hdr_u32 = z3.If(need_u, sentinel32, z3.Extract(31, 0, uncomp64))
    hdr_c32 = z3.If(need_c, sentinel32, z3.Extract(31, 0, comp64))
    hdr_o32 = z3.If(need_o, sentinel32, z3.Extract(31, 0, offset64))

    # Build variable-length 3-slot 64-bit payload in exact order: uncomp -> comp -> localOffset
    slot0 = z3.If(need_u, uncomp64, z3.If(need_c, comp64, z3.If(need_o, offset64, z3.BitVecVal(0, 64))))
    slot1 = z3.If(
        z3.And(need_u, need_c),
        comp64,
        z3.If(z3.And(z3.Xor(need_u, need_c), need_o), offset64, z3.BitVecVal(0, 64)),
    )
    slot2 = z3.If(z3.And(need_u, need_c, need_o), offset64, z3.BitVecVal(0, 64))
    written_bytes = (
        z3.If(need_u, z3.BitVecVal(8, 8), z3.BitVecVal(0, 8))
        + z3.If(need_c, z3.BitVecVal(8, 8), z3.BitVecVal(0, 8))
        + z3.If(need_o, z3.BitVecVal(8, 8), z3.BitVecVal(0, 8))
    )

    # Reader consumes 8-byte slots strictly on 0xFFFF_FFFF sentinel
    rd_need_u = hdr_u32 == sentinel32
    rd_need_c = hdr_c32 == sentinel32
    rd_need_o = hdr_o32 == sentinel32
    req_bytes = (
        z3.If(rd_need_u, z3.BitVecVal(8, 8), z3.BitVecVal(0, 8))
        + z3.If(rd_need_c, z3.BitVecVal(8, 8), z3.BitVecVal(0, 8))
        + z3.If(rd_need_o, z3.BitVecVal(8, 8), z3.BitVecVal(0, 8))
    )

    def read_slot(idx_expr):
        return z3.If(
            idx_expr == z3.BitVecVal(0, 8),
            slot0,
            z3.If(idx_expr == z3.BitVecVal(1, 8), slot1, slot2),
        )

    cur = z3.BitVecVal(0, 8)
    one8 = z3.BitVecVal(1, 8)
    parsed_u = z3.If(rd_need_u, read_slot(cur), z3.ZeroExt(32, hdr_u32))
    cur = z3.If(rd_need_u, cur + one8, cur)
    parsed_c = z3.If(rd_need_c, read_slot(cur), z3.ZeroExt(32, hdr_c32))
    cur = z3.If(rd_need_c, cur + one8, cur)
    parsed_o = z3.If(rd_need_o, read_slot(cur), z3.ZeroExt(32, hdr_o32))

    s_promo.add(
        z3.Or(
            written_bytes != req_bytes,
            parsed_u != uncomp64,
            parsed_c != comp64,
            parsed_o != offset64,
        )
    )
    require_unsat(s_promo, "ZIP64 selective promotion round-trip (all 8 sentinel subsets)")

    fields = (uncomp64, comp64, offset64)
    expressions = [hdr_u32, hdr_c32, hdr_o32, written_bytes, slot0, slot1, slot2]
    edges = [0, 1, 2**32-2, 2**32-1, 2**32, 2**64-1]
    cases = []
    for values in list(product(edges, repeat=3)) + [tuple(rng.getrandbits(64) for _ in fields) for _ in range(128)]:
        for force in (False, True):
            pairs = [(f, z3.BitVecVal(v, 64)) for f, v in zip(fields, values)]
            pairs.append((force64, z3.BoolVal(force)))
            row = [z3.simplify(z3.substitute(e, *pairs)).as_long() for e in expressions]
            cases.append([*values, *row[:3], *row[4:4+row[3]//8]])
    return cases


def zip_bounds():
    # Signed Int64 bounds arithmetic
    s_bounds = z3.Solver()
    zero64 = z3.BitVecVal(0, 64)
    hdr30 = z3.BitVecVal(30, 64)
    archive_size = z3.BitVec("archive_size", 64)
    cd_offset = z3.BitVec("cd_offset", 64)
    offset = z3.BitVec("offset", 64)
    comp_size = z3.BitVec("comp_size", 64)
    name_len16 = z3.BitVec("name_len16", 16)
    extra_len16 = z3.BitVec("extra_len16", 16)
    name_len = z3.ZeroExt(48, name_len16)
    extra_len = z3.ZeroExt(48, extra_len16)

    hdr_end = offset + hdr30
    name_end = hdr_end + name_len
    data_start = name_end + extra_len
    data_end = data_start + comp_size

    guards = z3.And(
        archive_size >= zero64,
        cd_offset >= zero64,
        cd_offset <= archive_size,
        offset >= zero64,
        comp_size >= zero64,
        z3.BVAddNoOverflow(offset, hdr30, True),
        hdr_end <= cd_offset,
        z3.BVAddNoOverflow(hdr_end, name_len, True),
        z3.BVAddNoOverflow(name_end, extra_len, True),
        z3.BVAddNoOverflow(data_start, comp_size, True),
        data_start >= zero64,
        name_end <= cd_offset,
        data_end <= cd_offset,
    )
    # Exact 128-bit widening sum must equal 64-bit signed data_end with zero signed wrap
    exact_end128 = (
        z3.SignExt(64, offset)
        + z3.BitVecVal(30, 128)
        + z3.SignExt(64, name_len)
        + z3.SignExt(64, extra_len)
        + z3.SignExt(64, comp_size)
    )
    s_bounds.add(
        guards,
        z3.Or(
            z3.SignExt(64, data_end) != exact_end128,
            exact_end128 > z3.SignExt(64, archive_size),
            z3.SignExt(64, offset) >= z3.SignExt(64, data_start),
            z3.SignExt(64, data_start) > z3.SignExt(64, data_end),
        ),
    )
    require_unsat(s_bounds, "ZIP64 signed Int64 local header + payload range containment")



def difat_count(fat):
    return choose(fat > 109, divide(fat - 109 + 126, 127), 0)


def difat_coord(k):
    return choose(k < 109, -1, divide(k - 109, 127)), choose(k < 109, k, (k - 109) % 127)


def difat_cases(rng):
    fat, k = z3.Ints("fat k")
    sectors = difat_count(fat)
    sector, slot = difat_coord(k)
    inverse = z3.If(sector == -1, slot, 109 + sector * 127 + slot)
    solver = z3.Solver()
    solver.add(fat > 0, k >= 0, k < fat, z3.Or(
        inverse != k, sector < -1, sector >= sectors, slot < 0, slot >= z3.If(sector == -1, 109, 127),
        109 + sectors * 127 < fat, z3.And(sectors > 0, 109 + (sectors - 1) * 127 >= fat)))
    require_unsat(solver, "DIFAT slot inverse, capacity and minimality")
    rows = []
    for n in [*range(1, 10), 108, 109, 110, 236, 237, *(rng.randint(10, 240) for _ in range(5))]:
        # Exactly n FAT sectors with one directory sector and one regular stream.
        payload = 127*n - difat_count(n) - 1
        rows.append(dict(bytes=payload * 512, count=difat_count(n), slots=[difat_coord(i) for i in range(n)]))
    return rows


def ordering(rng):
    # Use a stable subset of the Unicode table across Python and Swift runtimes.
    def key(name):
        units = name.encode("utf-16-le")
        folded = []
        for i in range(0, len(units), 2):
            u = int.from_bytes(units[i:i+2], "little")
            upper = chr(u).upper()
            folded.append(u if len(upper) != 1 or (u >= 128 and ord(upper) < 128) else ord(upper))
        return len(folded), folded

    alphabet = "azZıſsIßéÈΩωあ😀"
    names = words(alphabet, 1)[1:] + words("abZ", 2)[4:]
    pairs = list(product(names, repeat=2))
    pairs += [tuple("".join(rng.choices(alphabet, k=rng.randint(1, 15))) for _ in range(2)) for _ in range(512)]
    pairs += [("a"*30+"b", "A"*30+"a"), ("a"*31, "b"*30)]
    return [[a, b, "=" if key(a) == key(b) else "<" if key(a) < key(b) else ">"] for a, b in pairs]


def lcs(a, b):
    row = [0] * (len(b) + 1)
    for x in a:
        new = [0]
        for j, y in enumerate(b):
            new.append(choose(x == y, row[j] + 1, choose(row[j+1] >= new[-1], row[j+1], new[-1])))
        row = new
    return row[-1]


def _z3_elem(arr: list, idx_expr, default_val: int = -1):
    expr = z3.IntVal(default_val)
    for idx, val in enumerate(arr):
        expr = z3.If(idx_expr == idx, val, expr)
    return expr


def _prove_myers_for_shape(n: int, m: int) -> None:
    solver = z3.Solver()
    seq_a = [z3.Int(f"a_{i}") for i in range(n)]
    seq_b = [z3.Int(f"b_{j}") for j in range(m)]
    max_d = n + m
    max_snake = min(n, m)

    optimum = lcs(seq_a, seq_b)

    # Forward Myers V-vector trace (mirrors MyersLCS.tryBoundedMyers)
    diag_range = range(-max_d - 1, max_d + 2)
    v_cur = {k: z3.IntVal(0) for k in diag_range}
    trace: list[dict[int, z3.ArithRef]] = []
    reached_flags = []

    for d in range(max_d + 1):
        trace.append(dict(v_cur))
        v_next = dict(v_cur)
        hit_d = []
        for k in range(-d, d + 1, 2):
            move_down = (
                z3.BoolVal(True)
                if k == -d
                else (z3.BoolVal(False) if k == d else (v_cur[k - 1] < v_cur[k + 1]))
            )
            x_var = z3.Int(f"mx_{d}_{k}_0")
            solver.add(x_var == z3.If(move_down, v_cur[k + 1], v_cur[k - 1] + 1))
            for s in range(max_snake):
                y_var = x_var - k
                can_adv = z3.And(
                    x_var >= 0,
                    x_var < n,
                    y_var >= 0,
                    y_var < m,
                    _z3_elem(seq_a, x_var, -10) == _z3_elem(seq_b, y_var, -20),
                )
                x_nxt = z3.Int(f"mx_{d}_{k}_{s + 1}")
                solver.add(x_nxt == z3.If(can_adv, x_var + 1, x_var))
                x_var = x_nxt
            v_next[k] = x_var
            hit_d.append(z3.And(x_var >= n, x_var - k >= m))
        v_cur = v_next
        rf = z3.Bool(f"hit_{d}")
        solver.add(rf == z3.Or(hit_d))
        reached_flags.append(rf)

    final_d = z3.Int("final_d")
    fd_expr = z3.IntVal(max_d + 1)
    for d in range(max_d, -1, -1):
        fd_expr = z3.If(reached_flags[d], z3.IntVal(d), fd_expr)
    solver.add(final_d == fd_expr)

    # Backtrack edit-script reconstruction (mirrors MyersLCS.backtrackMyers)
    bx = z3.IntVal(n)
    by = z3.IntVal(m)
    eq_count = z3.IntVal(0)
    del_count = z3.IntVal(0)
    ins_count = z3.IntVal(0)
    bad_step = []

    for d in range(max_d, 0, -1):
        active = d <= final_d
        k = bx - by
        v_prev = trace[d]

        def v_lookup(diag_expr, table=v_prev):
            val = z3.IntVal(0)
            for dk, dv in table.items():
                val = z3.If(diag_expr == dk, dv, val)
            return val

        down = z3.Or(k == -d, z3.And(k != d, v_lookup(k - 1) < v_lookup(k + 1)))
        prev_k = z3.If(down, k + 1, k - 1)
        prev_x = z3.Int(f"px_{d}")
        prev_y = z3.Int(f"py_{d}")
        solver.add(prev_x == v_lookup(prev_k), prev_y == prev_x - prev_k)

        end_x = z3.If(down, prev_x, prev_x + 1)
        end_y = z3.If(down, prev_y + 1, prev_y)
        seg_eq = bx - end_x
        bad_step.append(z3.And(active, z3.Or(seg_eq < 0, bx - end_x != by - end_y)))
        for s in range(max_snake):
            in_seg = z3.And(active, s < seg_eq)
            ax = end_x + s
            ay = end_y + s
            bad_step.append(
                z3.And(
                    in_seg,
                    z3.Or(
                        ax < 0,
                        ax >= n,
                        ay < 0,
                        ay >= m,
                        _z3_elem(seq_a, ax, -10) != _z3_elem(seq_b, ay, -20),
                    ),
                )
            )
        # Verify the non-diagonal edit step lands inside valid sequence bounds
        bad_step.append(z3.And(active, down, z3.Or(prev_y < 0, prev_y >= m)))
        bad_step.append(z3.And(active, z3.Not(down), z3.Or(prev_x < 0, prev_x >= n)))

        nbx = z3.Int(f"bx_{d}")
        nby = z3.Int(f"by_{d}")
        solver.add(nbx == z3.If(active, prev_x, bx), nby == z3.If(active, prev_y, by))
        bx, by = nbx, nby
        eq_count = eq_count + z3.If(active, seg_eq, 0)
        ins_count = ins_count + z3.If(z3.And(active, down), 1, 0)
        del_count = del_count + z3.If(z3.And(active, z3.Not(down)), 1, 0)

    # Leading d == 0 diagonal snake (0, 0) -> (bx, by)
    bad_step.append(z3.Or(bx != by, bx < 0, bx > max_snake))
    for s in range(max_snake):
        bad_step.append(
            z3.And(s < bx, _z3_elem(seq_a, z3.IntVal(s), -10) != _z3_elem(seq_b, z3.IntVal(s), -20))
        )
    eq_total = eq_count + bx

    # Note: because backtrack partitions [0..n) seamlessly via exact equal/delete steps and
    # [0..m) via exact equal/insert steps with A[ax] == B[ay] on every equal step, applying
    # the edit script to A produces B[0..m) iff zero bad_step holds and totals match.
    solver.add(
        z3.Or(
            final_d > max_d,
            z3.Or(bad_step),
            eq_total + del_count != n,
            eq_total + ins_count != m,
            del_count + ins_count != final_d,
            del_count + ins_count != n + m - 2 * optimum,
        )
    )
    require_unsat(solver, f"MyersLCS soundness & LCS optimality (n={n}, m={m})")


def diffs(rng):
    for n, m in product(range(5), repeat=2):
        if n + m:
            _prove_myers_for_shape(n, m)
    pairs = list(product(words("ab", 4), repeat=2))
    pairs += [tuple("".join(rng.choices("abcde", k=rng.randint(5, 80))) for _ in range(2)) for _ in range(256)]
    return [dict(a=a, b=b, common=lcs(a, b)) for a, b in pairs]


def _z3_is_leap(y):
    return z3.Or(z3.And(y % 4 == 0, y % 100 != 0), y % 400 == 0)


def _z3_days_in_month(y, m):
    feb = z3.If(_z3_is_leap(y), z3.IntVal(29), z3.IntVal(28))
    is30 = z3.Or(m == 4, m == 6, m == 9, m == 11)
    return z3.If(m == 2, feb, z3.If(is30, z3.IntVal(30), z3.IntVal(31)))


def _z3_valid_date(y, m, d):
    return z3.And(y >= 1900, y <= 2400, m >= 1, m <= 12, d >= 1, d <= _z3_days_in_month(y, m))


def _z3_civil_to_serial(y_raw, m, d):
    """Exact Howard Hinnant civilToDaysSince1970 formula in Z3 integer arithmetic."""
    y = y_raw - z3.If(m <= 2, 1, 0)
    era = y / 400  # y >= 1899 > 0 across [1900, 2400]
    yoe = y - era * 400
    mp = m + z3.If(m > 2, -3, 9)
    doy = (153 * mp + 2) / 5 + d - 1
    doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146097 + doe - 719468


def _z3_days360_nasd(ys, ms, ds, ye, me, de):
    same = z3.And(ys == ye, ms == me, ds == de)
    s_feb_end = z3.And(ms == 2, ds == _z3_days_in_month(ys, 2))
    e_feb_end = z3.And(me == 2, de == _z3_days_in_month(ye, 2))
    d1_a = z3.If(ds == 31, 30, ds)
    d2_a = z3.If(z3.And(de == 31, d1_a == 30), 30, de)
    d2_b = z3.If(z3.And(s_feb_end, e_feb_end), 30, d2_a)
    d1_b = z3.If(s_feb_end, 30, d1_a)
    raw = (ye - ys) * 360 + (me - ms) * 30 + (d2_b - d1_b)
    return z3.If(same, 0, raw)


def _z3_days360_euro(ys, ms, ds, ye, me, de):
    d1 = z3.If(ds > 30, 30, ds)
    d2 = z3.If(de > 30, 30, de)
    return (ye - ys) * 360 + (me - ms) * 30 + (d2 - d1)


def day_counts(rng):
    ys, ms, ds = z3.Ints("ys ms ds")
    y1, m1, d1 = z3.Ints("y1 m1 d1")
    y2, m2, d2 = z3.Ints("y2 m2 d2")

    ser_s = _z3_civil_to_serial(ys, ms, ds)
    ser_1 = _z3_civil_to_serial(y1, m1, d1)
    ser_2 = _z3_civil_to_serial(y2, m2, d2)

    # Order-isomorphism of civilToDaysSince1970 over valid Gregorian dates
    s_iso = z3.Solver()
    lex_lt = z3.Or(
        ys < y1,
        z3.And(ys == y1, ms < m1),
        z3.And(ys == y1, ms == m1, ds < d1),
    )
    s_iso.add(
        _z3_valid_date(ys, ms, ds),
        _z3_valid_date(y1, m1, d1),
        lex_lt != (ser_s < ser_1),
    )
    require_unsat(s_iso, "Gregorian civilToDaysSince1970 strict order isomorphism")

    # Non-negativity, start==end => 0, and end-monotonicity for bases 0..4
    nasd_1 = _z3_days360_nasd(ys, ms, ds, y1, m1, d1)
    nasd_2 = _z3_days360_nasd(ys, ms, ds, y2, m2, d2)
    act_1 = ser_1 - ser_s
    act_2 = ser_2 - ser_s
    euro_1 = _z3_days360_euro(ys, ms, ds, y1, m1, d1)
    euro_2 = _z3_days360_euro(ys, ms, ds, y2, m2, d2)

    s_mono = z3.Solver()
    same_s1 = ser_s == ser_1
    s_mono.add(
        _z3_valid_date(ys, ms, ds),
        _z3_valid_date(y1, m1, d1),
        _z3_valid_date(y2, m2, d2),
        ser_s <= ser_1,
        ser_1 <= ser_2,
        z3.Or(
            nasd_1 < 0,
            act_1 < 0,
            euro_1 < 0,
            z3.And(same_s1, z3.Or(nasd_1 != 0, act_1 != 0, euro_1 != 0)),
            nasd_1 > nasd_2,  # Basis 0 (NASD/PSA 30/360)
            act_1 > act_2,    # Bases 1, 2, 3 (Actual/Actual, Actual/360, Actual/365 numerators)
            euro_1 > euro_2,  # Basis 4 (30E/360)
        ),
    )
    require_unsat(s_mono, "Day-count numerators non-negativity, zero-diagonal & end-monotonicity")


    def counts(a, b):
        args = [a.year, a.month, a.day, b.year, b.month, b.day]
        pairs = list(zip([ys, ms, ds, y1, m1, d1], map(z3.IntVal, args)))
        return [z3.simplify(z3.substitute(e, *pairs)).as_long() for e in (nasd_1, act_1, euro_1)]

    def serial(d, epoch):
        return (d - (date(1904, 1, 1) if epoch else date(1899, 12, 30))).days

    def coupon(mat, months):
        y, m = divmod(mat.year*12 + mat.month - 1 - months, 12)
        end = calendar.monthrange(y, m+1)[1]
        last = mat.day == calendar.monthrange(mat.year, mat.month)[1]
        return date(y, m+1, end if last else min(mat.day, end))

    month_end = [date(2024, 2, 25) + timedelta(days=i) for i in range(8)]
    dates = list(product(month_end, repeat=2))
    for _ in range(384):
        start = date(1950, 1, 1) + timedelta(days=rng.randrange(140000))
        dates.append((start, start + timedelta(days=rng.randrange(1, 5000))))
    days, coupons = [], []
    for start, end in dates:
        if end < start:
            continue
        for epoch in (0, 1):
            days.append([epoch, serial(start, epoch), serial(end, epoch), *counts(start, end)])
            if start == end:
                continue
            for freq in (1, 2, 4):
                step = 12 // freq
                k = max(1, ((end.year-start.year)*12 + end.month-start.month) // step)
                while coupon(end, k*step) > start:
                    k += 1
                prev, nxt = coupon(end, k*step), coupon(end, (k-1)*step)
                coupons.append([epoch, serial(start, epoch), serial(end, epoch), freq, k,
                                serial(prev, epoch), serial(nxt, epoch), *counts(prev, start)])
    return days, coupons


def shift(value, anchor, target, absolute, maximum):
    moved = choose(absolute, value, value + (target - anchor))
    return choose(moved < 1, 0, choose(moved > maximum, 0, moved))


def shifts(rng):
    for maximum in (16384, 1048576):
        value, anchor, target = z3.Ints("value anchor target")
        absolute = z3.Bool("absolute")
        solver = z3.Solver()
        for v in (value, anchor, target):
            solver.add(v >= 1, v <= maximum)
        result = shift(value, anchor, target, absolute, maximum)
        relative = value - anchor
        invalid = z3.Or(relative < 1-target, relative > maximum-target)
        solver.add(z3.Or(result < 0, result > maximum,
                         (result == 0) != z3.And(z3.Not(absolute), invalid),
                         z3.And(result != 0, shift(result, target, anchor, absolute, maximum) != value),
                         z3.And(absolute, result != value),
                         z3.And(z3.Not(absolute), result != 0, result-target != relative)))
        require_unsat(solver, f"reference displacement and inverse up to {maximum}")
    def coord(limit):
        return rng.choice([1, 2, limit - 1, limit, rng.randint(1, limit)])

    cases = []
    for _ in range(1024):
        a, b, c = (coord(16384) for _ in range(3))
        x, y, r = (coord(1048576) for _ in range(3))
        for ca, ra in product((0, 1), repeat=2):
            cases.append([a, x, b, y, c, r, ca, ra, shift(c, a, b, bool(ca), 16384), shift(r, x, y, bool(ra), 1048576)])
    return cases


def emu(rng):
    # Compare the Int64 overflow branch with an exact signed product.
    limit = 27_273_042_316_900
    x, y = z3.Ints("emu factor")
    product_value = x * y
    overflow = z3.Or(product_value < -(2**63), product_value >= 2**63)
    positive = (x >= 0) == (y >= 0)
    bounded = z3.If(product_value > limit, limit, z3.If(product_value < -limit, -limit, product_value))
    result = z3.If(overflow, z3.If(positive, limit, -limit), bounded)
    solver = z3.Solver()
    solver.add(x >= -limit, x <= limit, y >= -(2**63), y < 2**63,
               z3.Or(result < -limit, result > limit,
                     z3.And(result == limit, product_value < limit),
                     z3.And(result == -limit, product_value > -limit),
                     z3.And(result != limit, result != -limit, result != product_value)))
    require_unsat(solver, "EMU signed product saturation")
    cases = []
    edges = [-limit, -1, 0, 1, limit]
    pairs = list(product(edges, [-(2**63), *edges, 2**63-1]))
    pairs += [(rng.randint(-limit, limit), rng.randint(-500000, 500000)) for _ in range(256)]
    for value, factor in pairs:
        expected = z3.simplify(z3.substitute(result, (x, z3.IntVal(value)), (y, z3.IntVal(factor))))
        cases.append([value, factor, expected.as_long()])
    return cases


def main():
    rng = random.Random(20261224)
    results = {}
    zip_bounds()
    for model in (templates, zip_cases, ordering, difat_cases, diffs, shifts, emu):
        results[model.__name__] = model(rng)
        print(model.__name__, len(results[model.__name__]), flush=True)
    results["days"], results["coupons"] = day_counts(rng)
    print("days", len(results["days"]), "coupons", len(results["coupons"]), flush=True)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "vectors.json"
        path.write_text(json.dumps(results))
        subprocess.run(["swift", "test", "-debug-info-format", "none", "-j", "4", "--filter", "ModelComparisonTests"],
                       cwd=Path(__file__).resolve().parents[1], check=True,
                       env={**os.environ, "SWIFTOFFICE_VECTORS": str(path)})
        if not path.with_suffix(".checked").is_file():
            raise SystemExit("Swift did not consume the model vectors")


if __name__ == "__main__":
    main()
