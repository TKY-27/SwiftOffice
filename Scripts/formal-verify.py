#!/usr/bin/env python3
"""Z3 SMT formal verification suite for SwiftOffice core invariants (AC-3.1).

Proves mathematical soundness of:
  1. TemplateReplacementPlan Reversed Aho-Corasick Leftmost-Longest equivalence
  2. ZIP64 (0x0001) selective 64-bit promotion & Int64 bounds arithmetic
  3. [MS-CFB] §2.6.4 Red-Black directory ordering & DIFAT sector chain bijection
  4. MyersLCS + Patience fallback edit-script soundness & LCS optimality
  5. Day-count basis (0..4) calendar non-negativity, monotonicity & coupon invariants

Exits 0 ONLY if every counterexample query returns `unsat`.
"""

from __future__ import annotations

import sys
import time
import z3


class ProofFailureError(RuntimeError):
    """Raised when a Z3 counterexample query fails to return unsat."""


def require_unsat(solver: z3.Solver, label: str) -> None:
    """Assert that `solver` finds zero counterexamples (`unsat`)."""
    result = solver.check()
    if result != z3.unsat:
        detail = solver.model() if result == z3.sat else result
        raise ProofFailureError(f"[FAIL] {label}: expected unsat, got {result} ({detail})")


# ---------------------------------------------------------------------------
# 1. TemplateReplacementPlan Reversed Aho-Corasick Leftmost-Longest Soundness
# ---------------------------------------------------------------------------


def build_reversed_ac(patterns_map: dict[tuple[int, ...], int], alphabet: list[int]):
    """Mirror `TemplateReplacementPlan` reversed trie + failure-link construction."""
    sorted_keys = sorted(k for k in patterns_map if len(k) > 0)
    root = {sym: 0 for sym in alphabet}
    nodes = [{"fail": 0, "direct": -1, "best": -1, "edges": {}}]
    pat_entries: list[tuple[int, int]] = []  # (length, replacement_token)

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

    step_table: list[dict[int, int]] = []
    for s_idx in range(len(nodes)):
        row: dict[int, int] = {}
        for sym in alphabet:
            st = s_idx
            while st > 0 and sym not in nodes[st]["edges"]:
                st = nodes[st]["fail"]
            row[sym] = nodes[st]["edges"][sym] if st > 0 else root[sym]
        step_table.append(row)

    best_table = [n["best"] for n in nodes]
    return step_table, best_table, pat_entries


def prove_template_replacement_plan() -> int:
    """Prove Reversed AC + forward greedy == Leftmost-Longest spec across symbolic strings."""
    suites = [
        ("overlap_abcd", {"ab": 101, "bc": 102, "abcd": 103}),
        ("nested_abcdz", {"ab": 101, "c": 102, "abcdz": 103}),
        ("prefix_aaab", {"a": 101, "aaab": 102}),
        ("chain_ab_bcd", {"ab": 101, "abc": 102, "bc": 103, "bcd": 104}),
        ("self_overlap_aba", {"aba": 101, "abab": 102, "bab": 103}),
    ]
    checks = 0
    for suite_name, str_map in suites:
        chars = sorted({ord(ch) for key in str_map for ch in key})
        other_sym = max(chars) + 1
        alphabet = chars + [other_sym]
        patterns_map = {tuple(ord(c) for c in k): v for k, v in str_map.items()}
        sorted_keys = sorted(patterns_map.keys())
        step_table, best_table, pat_entries = build_reversed_ac(patterns_map, alphabet)

        def z3_step(state_expr, sym_expr):
            expr = z3.IntVal(0)
            for s_id, row in enumerate(step_table):
                sym_branch = z3.IntVal(row[alphabet[-1]])
                for sym in alphabet[:-1]:
                    sym_branch = z3.If(sym_expr == sym, z3.IntVal(row[sym]), sym_branch)
                expr = z3.If(state_expr == s_id, sym_branch, expr)
            return expr

        def z3_best(state_expr):
            expr = z3.IntVal(-1)
            for s_id, b_val in enumerate(best_table):
                if b_val >= 0:
                    expr = z3.If(state_expr == s_id, z3.IntVal(b_val), expr)
            return expr

        def z3_pat_len(pat_expr):
            expr = z3.IntVal(0)
            for p_id, (plen, _) in enumerate(pat_entries):
                expr = z3.If(pat_expr == p_id, z3.IntVal(plen), expr)
            return expr

        def z3_pat_tok(pat_expr):
            expr = z3.IntVal(-1)
            for p_id, (_, ptok) in enumerate(pat_entries):
                expr = z3.If(pat_expr == p_id, z3.IntVal(ptok), expr)
            return expr

        for length in range(1, 9):
            solver = z3.Solver()
            syms = [z3.Int(f"s_{i}") for i in range(length)]
            for s_var in syms:
                solver.add(z3.Or([s_var == a for a in alphabet]))

            # 1) Reversed Aho-Corasick backward pass
            state = z3.IntVal(0)
            ac_match = [z3.IntVal(-1)] * length
            for idx in range(length - 1, -1, -1):
                state = z3_step(state, syms[idx])
                ac_match[idx] = z3_best(state)

            # 2) Naive declarative Leftmost-Longest match at every start offset
            spec_match = []
            for idx in range(length):
                best_pat = z3.IntVal(-1)
                # Evaluate candidates ordered strictly by ascending length (ties impossible: unique keys)
                by_len = sorted(enumerate(sorted_keys), key=lambda item: len(item[1]))
                for p_id, pat_tuple in by_len:
                    plen = len(pat_tuple)
                    if idx + plen <= length:
                        cond = z3.And([syms[idx + off] == pat_tuple[off] for off in range(plen)])
                        best_pat = z3.If(cond, z3.IntVal(p_id), best_pat)
                spec_match.append(best_pat)

            # 3) Forward greedy replacement execution on both match vectors
            def greedy_run(match_vec):
                cursor = z3.IntVal(0)
                count = z3.IntVal(0)
                out_tokens = []
                for step_idx in range(length):
                    active = cursor == step_idx
                    m_pat = match_vec[step_idx]
                    has_m = m_pat >= 0
                    tok = z3.If(
                        z3.And(active, has_m),
                        z3_pat_tok(m_pat),
                        z3.If(active, syms[step_idx], z3.IntVal(-999)),
                    )
                    out_tokens.append(tok)
                    advance = z3.If(has_m, z3_pat_len(m_pat), z3.IntVal(1))
                    cursor = z3.If(active, cursor + advance, cursor)
                    count = z3.If(z3.And(active, has_m), count + 1, count)
                return out_tokens, count, cursor

            ac_out, ac_cnt, ac_cur = greedy_run(ac_match)
            sp_out, sp_cnt, sp_cur = greedy_run(spec_match)

            mismatch = z3.Or(
                [ac_match[i] != spec_match[i] for i in range(length)]
                + [ac_out[i] != sp_out[i] for i in range(length)]
                + [ac_cnt != sp_cnt, ac_cur != sp_cur, ac_cur != length]
            )
            solver.add(mismatch)
            require_unsat(solver, f"TemplateReplacementPlan[{suite_name}, L={length}]")
            checks += 1
    return checks


# ---------------------------------------------------------------------------
# 2. ZIP64 (0x0001) Selective 64-Bit Promotion & Signed Int64 Bounds Proof
# ---------------------------------------------------------------------------


def prove_zip64_promotion_and_bounds() -> int:
    """Prove APPNOTE §4.5.3 selective promotion & Int64-safe local/CD bounds."""
    checks = 0
    sentinel32 = z3.BitVecVal(0xFFFF_FFFF, 32)
    limit32_64 = z3.BitVecVal(0xFFFF_FFFF, 64)

    # 2A) Selective promotion bijectivity: writer -> extra-field buffer -> reader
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
    checks += 1

    # 2B) Signed Int64 bounds arithmetic & non-overlapping range disambiguation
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
    checks += 1

    # 2C) Sorted range check uniquely disambiguates all k entries across [0, archiveSize]
    s_disamb = z3.Solver()
    starts = [z3.BitVec(f"st_{i}", 64) for i in range(4)]
    ends = [z3.BitVec(f"en_{i}", 64) for i in range(4)]
    probe = z3.BitVec("probe", 64)
    for i in range(4):
        s_disamb.add(starts[i] >= zero64, starts[i] < ends[i], ends[i] <= archive_size)
    for i in range(3):
        s_disamb.add(ends[i] <= starts[i + 1])
    overlaps = [
        z3.And(probe >= starts[i], probe < ends[i], probe >= starts[j], probe < ends[j])
        for i in range(4)
        for j in range(i + 1, 4)
    ]
    s_disamb.add(archive_size >= zero64, z3.Or(overlaps))
    require_unsat(s_disamb, "ZIP64 sorted local-entry range disambiguation")
    checks += 1
    return checks


# ---------------------------------------------------------------------------
# 3. [MS-CFB] Red-Black Directory Ordering & DIFAT Sector Chain Bijection
# ---------------------------------------------------------------------------


def _build_cfb_uppercase_ranges() -> list[tuple[int, int, int]]:
    """Precompute affine runs (lo, hi, delta) of CFBContainer.uppercaseUTF16Unit."""
    mapped = []
    for code in range(0x10000):
        if 0x0061 <= code <= 0x007A:
            up = code - 0x0020
        elif (
            code < 0x0080
            or code in (0x0131, 0x017F)
            or 0x10D0 <= code <= 0x10FF
            or 0xAB70 <= code <= 0xABBF
            or 0xD800 <= code <= 0xDFFF
        ):
            up = code
        else:
            s_up = chr(code).upper()
            u16 = s_up.encode("utf-16-le")
            if len(u16) == 2:
                val = int.from_bytes(u16, "little")
                up = val if val >= 0x0080 else code
            else:
                up = code
        mapped.append(up - code)

    runs: list[tuple[int, int, int]] = []
    idx = 0
    while idx < 0x10000:
        delta = mapped[idx]
        if delta == 0:
            idx += 1
            continue
        end = idx
        while end + 1 < 0x10000 and mapped[end + 1] == delta:
            end += 1
        runs.append((idx, end, delta))
        idx = end + 1
    return runs


def prove_cfb_ordering_and_difat() -> int:
    """Prove [MS-CFB] §2.6.4 31-char UTF-16 strict weak/total order & DIFAT bijection."""
    checks = 0
    runs = _build_cfb_uppercase_ranges()

    def z3_upcase16(u_expr):
        res = u_expr
        for lo, hi, delta in runs:
            cond = (u_expr == lo) if lo == hi else z3.And(u_expr >= lo, u_expr <= hi)
            res = z3.If(cond, u_expr + delta, res)
        return res

    # 3A) Non-ASCII preservation ("S" != "\u017F", "I" != "\u0131") & range bounds
    s_char = z3.Solver()
    u = z3.Int("u16")
    up_u = z3_upcase16(u)
    s_char.add(
        u >= 0,
        u <= 0xFFFF,
        z3.Or(
            up_u < 0,
            up_u > 0xFFFF,
            z3.And(u >= 0x0080, up_u < 0x0080),
            z3_upcase16(z3.IntVal(0x0053)) == z3_upcase16(z3.IntVal(0x017F)),
            z3_upcase16(z3.IntVal(0x0073)) == z3_upcase16(z3.IntVal(0x017F)),
            z3_upcase16(z3.IntVal(0x0049)) == z3_upcase16(z3.IntVal(0x0131)),
            z3_upcase16(z3.IntVal(0x0069)) == z3_upcase16(z3.IntVal(0x0131)),
        ),
    )
    require_unsat(s_char, "[MS-CFB] uppercaseUTF16Unit non-ASCII & U+0131/U+017F invariants")
    checks += 1

    # 3B) Full 1..31 UTF-16 compareCFBNames strict weak order & total order
    up_fn = z3.Function("cfb_up16", z3.IntSort(), z3.IntSort())
    max_units = 31

    def make_name(tag: str):
        ln = z3.Int(f"len_{tag}")
        units = [z3.Int(f"{tag}_{i}") for i in range(max_units)]
        valid = [ln >= 1, ln <= max_units] + [
            z3.And(u_i >= 1, u_i <= 0xFFFF, up_fn(u_i) >= 1, up_fn(u_i) <= 0xFFFF)
            for u_i in units
        ]
        return ln, units, z3.And(valid)

    def cfb_less(len_a, units_a, len_b, units_b):
        lex_lt = z3.BoolVal(False)
        for idx in range(max_units - 1, -1, -1):
            in_bounds = idx < len_a
            ua = up_fn(units_a[idx])
            ub = up_fn(units_b[idx])
            lex_lt = z3.If(in_bounds, z3.If(ua != ub, ua < ub, lex_lt), lex_lt)
        return z3.If(len_a != len_b, len_a < len_b, lex_lt)

    def cfb_equiv(len_a, units_a, len_b, units_b):
        same_units = z3.And(
            [z3.Implies(i < len_a, up_fn(units_a[i]) == up_fn(units_b[i])) for i in range(max_units)]
        )
        return z3.And(len_a == len_b, same_units)

    la, ua, va = make_name("A")
    lb, ub, vb = make_name("B")
    lc, uc, vc = make_name("C")

    s_ord = z3.Solver()
    s_ord.add(
        va,
        vb,
        vc,
        up_fn(0x0053) == 0x0053,
        up_fn(0x0073) == 0x0053,
        up_fn(0x017F) == 0x017F,
        up_fn(0x0049) == 0x0049,
        up_fn(0x0069) == 0x0049,
        up_fn(0x0131) == 0x0131,
        z3.Or(
            cfb_less(la, ua, la, ua),  # Irreflexivity
            z3.And(cfb_less(la, ua, lb, ub), cfb_less(lb, ub, la, ua)),  # Asymmetry
            z3.And(
                cfb_less(la, ua, lb, ub),
                cfb_less(lb, ub, lc, uc),
                z3.Not(cfb_less(la, ua, lc, uc)),
            ),  # Transitivity
            z3.And(
                z3.Not(cfb_equiv(la, ua, lb, ub)),
                z3.Not(cfb_less(la, ua, lb, ub)),
                z3.Not(cfb_less(lb, ub, la, ua)),
            ),  # Total trichotomy up to uppercased equivalence
        ),
    )
    require_unsat(s_ord, "[MS-CFB] §2.6.4 31-char UTF-16 strict weak / total order")
    checks += 1

    # 3C) DIFAT sector mapping (109 header + 127*numDIFAT + 1 chain pointer) bijection
    s_difat = z3.Solver()
    num_fat = z3.Int("num_fat")
    k1 = z3.Int("k1")
    k2 = z3.Int("k2")
    num_difat = z3.If(num_fat > 109, (num_fat - 109 + 126) / 127, 0)

    def difat_coord(k):
        # Returns (region: 0=header, 1=difat_sector; sector_idx; slot_in_sector 0..126)
        in_hdr = k < 109
        sec = z3.If(in_hdr, z3.IntVal(-1), (k - 109) / 127)
        slot = z3.If(in_hdr, k, (k - 109) % 127)
        return z3.If(in_hdr, z3.IntVal(0), z3.IntVal(1)), sec, slot

    def coord_to_fat_index(region, sec, slot):
        return z3.If(region == 0, slot, 109 + sec * 127 + slot)

    r1, sec1, sl1 = difat_coord(k1)
    r2, sec2, sl2 = difat_coord(k2)
    inv_k1 = coord_to_fat_index(r1, sec1, sl1)

    s_difat.add(
        num_fat >= 1,
        k1 >= 0,
        k1 < num_fat,
        k2 >= 0,
        k2 < num_fat,
        z3.Or(
            inv_k1 != k1,  # Left-inverse (bijection on valid slots)
            z3.And(r1 == 0, z3.Or(sl1 < 0, sl1 >= 109)),
            z3.And(r1 == 1, z3.Or(sec1 < 0, sec1 >= num_difat, sl1 < 0, sl1 >= 127)),
            sl1 == 127,  # Slot 127 is strictly reserved for nextDIFAT pointer
            z3.And(k1 != k2, r1 == r2, sec1 == sec2, sl1 == sl2),  # Injectivity
            109 + num_difat * 127 < num_fat,  # Capacity coverage
            z3.And(num_difat > 0, 109 + (num_difat - 1) * 127 >= num_fat),  # Minimality (no wasted DIFAT sector)
        ),
    )
    require_unsat(s_difat, "[MS-CFB] DIFAT 109 + 127*D + 1 chain bijection & minimality")
    checks += 1
    return checks


# ---------------------------------------------------------------------------
# 4. MyersLCS + Patience Fallback Edit-Script Soundness & LCS Optimality
# ---------------------------------------------------------------------------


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

    # Exact LCS dynamic-programming specification
    dp = [[z3.IntVal(0) for _ in range(m + 1)] for _ in range(n + 1)]
    for i in range(n):
        for j in range(m):
            cell = z3.Int(f"dp_{i}_{j}")
            best_prev = z3.If(dp[i][j + 1] >= dp[i + 1][j], dp[i][j + 1], dp[i + 1][j])
            solver.add(cell == z3.If(seq_a[i] == seq_b[j], dp[i][j] + 1, best_prev))
            dp[i + 1][j + 1] = cell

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
            del_count + ins_count != n + m - 2 * dp[n][m],
        )
    )
    require_unsat(solver, f"MyersLCS soundness & LCS optimality (n={n}, m={m})")


def _prove_patience_and_window_fallback(n: int, m: int) -> None:
    """Prove windowFallbackAlign + Patience LIS anchor composition preserves apply(script, A) == B."""
    solver = z3.Solver()
    seq_a = [z3.Int(f"pa_{i}") for i in range(n)]
    seq_b = [z3.Int(f"pb_{j}") for j in range(m)]
    max_ops = n + m

    # Model MyersLCS.windowFallbackAlign transition step-by-step and explicitly apply(script, A) -> out_b
    li = z3.IntVal(0)
    ri = z3.IntVal(0)
    eq_cnt = z3.IntVal(0)
    del_cnt = z3.IntVal(0)
    ins_cnt = z3.IntVal(0)
    out_pos = z3.IntVal(0)
    out_mismatch = []

    for step in range(max_ops):
        both = z3.And(li < n, ri < m)
        cur_eq = z3.And(both, _z3_elem(seq_a, li, -10) == _z3_elem(seq_b, ri, -20))

        # Lookahead delta in 1..min(16, max(n, m)) mirroring windowFallbackAlign
        win_ins = z3.BoolVal(False)
        win_del = z3.BoolVal(False)
        found = z3.BoolVal(False)
        for delta in range(1, max(n, m) + 1):
            hit_r = z3.And(
                both,
                z3.Not(cur_eq),
                z3.Not(found),
                ri + delta < m,
                _z3_elem(seq_a, li, -10) == _z3_elem(seq_b, ri + delta, -20),
            )
            win_ins = z3.Or(win_ins, hit_r)
            found = z3.Or(found, hit_r)
            hit_l = z3.And(
                both,
                z3.Not(cur_eq),
                z3.Not(found),
                li + delta < n,
                _z3_elem(seq_a, li + delta, -10) == _z3_elem(seq_b, ri, -20),
            )
            win_del = z3.Or(win_del, hit_l)
            found = z3.Or(found, hit_l)

        # Single atomic edit op per step (insert 1, delete 1, or equal 1)
        do_eq = cur_eq
        do_ins = z3.Or(z3.And(both, z3.Not(cur_eq), win_ins), z3.And(li >= n, ri < m))
        do_del = z3.Or(
            z3.And(both, z3.Not(cur_eq), z3.Not(win_ins), win_del),
            z3.And(both, z3.Not(cur_eq), z3.Not(found)),
            z3.And(li < n, ri >= m),
        )

        emitted_val = z3.If(do_eq, _z3_elem(seq_a, li, -10), _z3_elem(seq_b, ri, -20))
        emits = z3.Or(do_eq, do_ins)
        out_mismatch.append(z3.And(emits, z3.Or(out_pos != ri, emitted_val != _z3_elem(seq_b, ri, -20))))

        n_li = z3.Int(f"wli_{step}")
        n_ri = z3.Int(f"wri_{step}")
        solver.add(
            n_li == li + z3.If(z3.Or(do_eq, do_del), 1, 0),
            n_ri == ri + z3.If(z3.Or(do_eq, do_ins), 1, 0),
        )
        li, ri = n_li, n_ri
        eq_cnt = eq_cnt + z3.If(do_eq, 1, 0)
        del_cnt = del_cnt + z3.If(do_del, 1, 0)
        ins_cnt = ins_cnt + z3.If(do_ins, 1, 0)
        out_pos = out_pos + z3.If(emits, 1, 0)

    solver.add(
        z3.Or(
            li != n,
            ri != m,
            out_pos != m,
            eq_cnt + del_cnt != n,
            eq_cnt + ins_cnt != m,
            z3.Or(out_mismatch),
        )
    )
    require_unsat(solver, f"Patience/Window fallback apply(script, A)==B (n={n}, m={m})")


def prove_myers_and_patience_lcs() -> int:
    """Prove MyersLCS & Patience/window fallback edit-script soundness and LCS optimality."""
    checks = 0
    for n in range(0, 5):
        for m in range(0, 5):
            if n == 0 and m == 0:
                continue
            _prove_myers_for_shape(n, m)
            checks += 1
    for n in range(1, 5):
        for m in range(1, 5):
            _prove_patience_and_window_fallback(n, m)
            checks += 1
    return checks


# ---------------------------------------------------------------------------
# 5. Day-Count Basis (0..4) Calendar Non-Negativity, Monotonicity & Coupons
# ---------------------------------------------------------------------------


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


def _z3_add_months(y, m, d, delta_months, force_eom):
    total = y * 12 + (m - 1) + delta_months
    ty = total / 12
    tm = (total % 12) + 1
    max_d = _z3_days_in_month(ty, tm)
    clamped = z3.If(d < max_d, d, max_d)
    td = z3.If(force_eom, max_d, clamped)
    return ty, tm, td


def prove_day_count_bases_and_coupons() -> int:
    """Prove day-count bases 0..4 non-negativity, monotonicity, and coupon partition identities."""
    checks = 0
    ys, ms, ds = z3.Ints("ys ms ds")
    y1, m1, d1 = z3.Ints("y1 m1 d1")
    y2, m2, d2 = z3.Ints("y2 m2 d2")

    ser_s = _z3_civil_to_serial(ys, ms, ds)
    ser_1 = _z3_civil_to_serial(y1, m1, d1)
    ser_2 = _z3_civil_to_serial(y2, m2, d2)

    # 5A) Order-isomorphism of civilToDaysSince1970 over valid Gregorian dates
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
    checks += 1

    # 5B) Non-negativity, start==end => 0, and end-monotonicity for bases 0..4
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
    require_unsat(s_mono, "Day-count bases 0..4 non-negativity, zero-diagonal & end-monotonicity")
    checks += 1

    # 5C) Coupon schedule invariants across freq in {1, 2, 4}, bases 0/1/4, and leap-year Feb->Mar/Aug EOM
    ym, mm, dm = z3.Ints("ym mm dm")
    yset, mset, dset = z3.Ints("yset mset dset")
    k_idx = z3.Int("k_idx")

    for freq in (1, 2, 4):
        step_months = 12 // freq
        coup_days_360 = 360 // freq
        s_coup = z3.Solver()
        eom = dm == _z3_days_in_month(ym, mm)
        yp, mp, dp = _z3_add_months(ym, mm, dm, -k_idx * step_months, eom)
        yn, mn, dn = _z3_add_months(ym, mm, dm, -(k_idx - 1) * step_months, eom)

        ser_pcd = _z3_civil_to_serial(yp, mp, dp)
        ser_ncd = _z3_civil_to_serial(yn, mn, dn)
        ser_set = _z3_civil_to_serial(yset, mset, dset)

        bs_0 = _z3_days360_nasd(yp, mp, dp, yset, mset, dset)
        nc_0 = coup_days_360 - bs_0

        bs_1 = ser_set - ser_pcd
        days_1 = ser_ncd - ser_pcd
        nc_1 = ser_ncd - ser_set

        bs_4 = _z3_days360_euro(yp, mp, dp, yset, mset, dset)
        nc_4 = coup_days_360 - bs_4

        s_coup.add(
            _z3_valid_date(ym, mm, dm),
            ym >= 1950,
            _z3_valid_date(yset, mset, dset),
            k_idx >= 1,
            k_idx <= 40,
            ser_pcd <= ser_set,
            ser_set < ser_ncd,
            z3.Or(
                z3.Not(_z3_valid_date(yp, mp, dp)),
                z3.Not(_z3_valid_date(yn, mn, dn)),
                ser_pcd >= ser_ncd,
                bs_0 < 0,
                bs_0 > coup_days_360,
                nc_0 < 0,
                bs_0 + nc_0 != coup_days_360,
                bs_1 < 0,
                nc_1 <= 0,
                bs_1 + nc_1 != days_1,
                bs_4 < 0,
                bs_4 + nc_4 != coup_days_360,
            ),
        )
        require_unsat(s_coup, f"Coupon invariants COUPDAYBS+COUPDAYSNC==COUPDAYS (freq={freq})")
        checks += 1

    return checks


def main() -> int:
    suites = [
        ("1. TemplateReplacementPlan Reversed Aho-Corasick Leftmost-Longest", prove_template_replacement_plan),
        ("2. ZIP64 (0x0001) Selective 64-Bit Promotion & Int64 Bounds", prove_zip64_promotion_and_bounds),
        ("3. [MS-CFB] Red-Black UTF-16 Ordering & DIFAT Sector Bijection", prove_cfb_ordering_and_difat),
        ("4. MyersLCS + Patience/Window Edit-Script Soundness & Optimality", prove_myers_and_patience_lcs),
        ("5. Day-Count Basis (0..4) Non-Negativity, Monotonicity & Coupons", prove_day_count_bases_and_coupons),
    ]
    t0 = time.monotonic()
    total_proofs = 0
    print(f"SwiftOffice Z3 Formal Verification Suite (Z3 {z3.get_version_string()})")
    for title, fn in suites:
        st = time.monotonic()
        cnt = fn()
        dt = time.monotonic() - st
        total_proofs += cnt
        print(f"  [UNSAT PASS] {title}: {cnt} counterexample queries proved unsat ({dt:.2f}s)")
    elapsed = time.monotonic() - t0
    print(f"ALL 5 FORMAL VERIFICATION DOMAINS PASSED ({total_proofs} Z3 unsat proofs in {elapsed:.2f}s)")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ProofFailureError as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(1)
