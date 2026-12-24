# What the verification scripts check

Run `python3 Scripts/formal-verify.py` with `z3-solver` installed in a Python environment and Swift on PATH.
It first searches for counterexamples in Python models. A satisfiable or unknown result fails the run.
It then writes temporary vectors, runs `ModelComparisonTests` and requires a receipt from Swift.
The models are handwritten. A theorem about them does not establish that every Swift input behaves the same way.

## Review of the original queries

| Query | Scope and judgment | Comparison with the implementation |
|---|---|---|
| Template replacement | Five dictionaries, lengths 1–8 over the dictionary characters plus one other symbol. Comparing longest matches with literal search is meaningful. Both outputs used the same greedy emitter, so their equality did not check that emitter. | Retain the matcher check. Run its tables and compare the text and count with Swift for lengths 0–3 exhaustively and seeded longer strings. This covers ASCII, excluding the extra normalization variants in Swift. |
| ZIP64 promotion | All three unsigned 64-bit fields, both force flags, all eight sentinel subsets. Packing and sequential unpacking are distinct. | Matches the standard central record. Feed the actual reader the model's headers and slots for a boundary product and seeded values. Test emitted forced headers separately. No disk field or nonstandard fixed-layout recovery is modeled. |
| Local ZIP extent | Signed 64-bit nonnegative offsets and sizes, 16-bit name and extra lengths. Compare the checked sum with a widened sum. | Mirrors the arithmetic guards in the in-memory reader, assuming the central directory is within the archive. No claim about parsing or streaming. |
| Sorted ZIP extents | Only four ranges. The query assumes adjacent disjointness and derives pairwise disjointness. Valid but it cannot check sorting or rejection. | Removed. Swift sorts and checks its actual number of ranges. |
| Compound file names | All 65,536 code units for selected uppercase properties, then lengths 1–31 for a length-first order under an abstract fold. The mapping exceptions were built into the model. The order theorem says nothing about the tree or the actual Unicode table. | Replaced with Swift insertion, collision and order checks for pairs of small names and seeded longer names, including 31 units. Python and Swift may use different Unicode versions. |
| DIFAT | Positive FAT counts, unbounded integer arithmetic. Slot inverse, capacity and minimal sector count are meaningful. They do not establish chain wiring. | Use the same 109/127 layout to inspect the header, every occupied slot and next pointers in real v3 archives, including transitions at 110 and 237 FAT sectors. |
| Myers | Both lengths 0–4 except the empty pair, symbolic integer elements. A separate dynamic program checks optimality and the trace checks alignment. | Compare real edits with the same dynamic program for all binary strings through length 4 and seeded strings up to length 80. Check every index and equality. |
| Patience and window fallback | Lengths 1–4 on both sides. No LIS anchors, single edits instead of whole skips, and a different no-hit transition. Swift reaches neither fallback at these sizes. | Removed. Two large disjoint inputs, with and without a unique common anchor, exercise real fallback replay. No optimality claim. |
| Gregorian order and day counts | Valid Gregorian dates in 1900–2400. Strict order, nonnegative forward counts, zero diagonal and monotonic end dates for NASD, actual and European numerators. No proof of fractions or Excel's fictitious date. | Compare NASD, European and the actual/360 and actual/365 fractions on month-end and seeded dates in both Excel systems. Swift also distinguishes standalone US DAYS360 from NASD. |
| Coupons | Maturities in 1950–2400, settlements in 1900–2400, indices 1–40 and frequencies 1, 2, 4. Bracketing was assumed. The sums for bases 0 and 4 were true by subtraction and the actual-day sum telescoped. Some ordering and range checks were meaningful. | Replaced with calendar-based bracketing and comparison of all six schedule outputs for all five bases. Bases 2 and 3 use actual elapsed days but fixed denominators. The 2,400-period limit has a separate regression. |

The new displacement query covers every valid anchor, target, coordinate and absolute flag on each Excel axis.
It checks rejection outside the grid, displacement and reversibility. Swift comparisons exercise single A1 cells.
The EMU query checks signed integer multiplication and saturation for clamped lengths and signed 64-bit factors.
It assumes the overflow flag follows its contract. It does not cover floating-point conversion.
Swift also enumerates columns A–XFD and both serial calendars through 9999-12-31 against month lengths, including 1900 serials 0 and 60.
These are exhaustive tests of these specific conversions.

## Mutation testing

Run `python3 Scripts/mutation-test.py --dry-run` to see the fixed sample. Use `--output results.jsonl` to record the run
or `--only 1,2` to reproduce particular IDs on the same source revision. The workflow divides the sample
across six jobs. It takes a seed when started by hand, and a new one every month. Each copies the package into a temporary directory, compiles alternate expressions together and selects
one per fresh process. An unmutated pass must succeed for each filter. A build failure stops the job.
Only a failing test or a test crash counts as a kill. Timeouts and runner errors fail the job and are excluded from the score.

The sample selects one alternative per matching line, then samples lines without replacement. It covers selected ZIP and CFB
writer routines, XML output, sheet and table references, date and bond calculations, and Word inline XML.
It does not measure cryptographic protections, all save paths, or the whole suite. A survivor means the selected tests passed.

### Results in December 2026

| Sample | Detected |
|---|---:|
| Seed 20261224, before the tests were extended | 154 of 300 |
| Seed 20261224, after the tests were extended with its survivors in view | 289 of 300 |
| Seed 4711, only the 96 changes that the first sample did not contain | 76 of 96 |

The last line is the fairest one, because nobody had looked at those changes when the tests were written. It also shows
how small the pool is: the two samples share 204 changes. Tests for the gaps that could give a wrong file or a wrong result
were added afterwards, so that line cannot be repeated with the current tests.

## Fuzzing

The package in `Fuzz` feeds changed files to the library under libFuzzer and Address Sanitizer. It needs Linux, because
Apple's toolchain has no libFuzzer. A mutator unpacks ZIP files, compound files and PNG pictures, changes one part and
packs them again, so that most inputs pass the checksums and reach the parsers. Besides crashes, a run stops at an input
that takes more than 60 seconds or 2.5 GB, and at a broken promise:

- What the library saves, it opens again with the default limits, with the same text. An edit is still there.
- The incremental inflater, the one-shot inflater and zlib agree. So do both ZIP readers, and both Excel readers.
- Saved XML, ZIP and compound files read back equal, and canonical XML stays as it is.

Pull requests that change the sources run a fixed set of inputs. The long run starts weekly or by hand
(`gh workflow run fuzz.yml -f minutes=60`), continues from the inputs of the last one, uploads what it found, and prints
the coverage of every parser. To repeat a finding on any platform:

```bash
FUZZ_TARGET=document swift run --package-path Fuzz -c release -Xswiftc -enable-testing Fuzz crash-1234
```

### Results in December 2026

Two runs with 84 hours of processor time. Edges are those that the last run reached, of 785,570 in the library and the fuzzer.

| Inputs | Target | Executions | Edges |
|---|---|---:|---:|
| Word | `document` | 202,083 | 49,312 |
| Excel, `.xlsb` | `document` | 429,511 | 49,704 |
| PowerPoint | `document` | 238,101 | 35,831 |
| OpenDocument | `document` | 92,495 | 51,752 |
| `.doc`, `.xls`, `.ppt` | `document` | 400,223 | 52,346 |
| Encrypted and signed files | `document` | 914,172 | 43,750 |
| ZIP, OPC and compound files | `archive` | 7,384,526 | 4,536 |
| DEFLATE | `inflate` | 2,640,268 | 1,061 |
| XML and canonical XML | `xml` | 2,237,780 | 3,137 |
| PNG, JPEG, BMP, WMF, EMF | `image` | 985,315 | 12,179 |
| TrueType, CFF and shaping | `font` | 14,253,136 | 5,441 |
| Formulas, number formats, CSV, LaTeX | `text` | 2,008,637 | 47,407 |

OpenDocument files run slowest, at about 15 inputs a second. Least reached are signature checks (59% of the lines of
`XMLDSigCrypto.swift`), decryption (56%), BMP pictures (73%) and some functions: dynamic arrays (36%) and odd bond periods (39%).
