#!/bin/bash
# fuzz.sh build                    builds the fuzzer (Linux only: Apple's toolchain has no libFuzzer)
# fuzz.sh run <corpus> <minutes>   fuzzes, reports each kind of failure once and fails if there is one
# All files are in $FUZZ_HOME, by default /tmp/fuzz. `run` expects the folder `seeds` there and leaves `corpus` and `found`.
set -euo pipefail
cd "$(dirname "$0")"
home=${FUZZ_HOME:-/tmp/fuzz}

if [ "$1" = build ]; then
  # The default of -sanitize=fuzzer is a kind of coverage that libFuzzer no longer reads, so this names the kind.
  options=(-c release --sanitize=address -Xswiftc -sanitize=fuzzer -Xswiftc -enable-testing -Xswiftc -DLIBFUZZER
    -Xswiftc -sanitize-coverage=edge,trace-cmp,inline-8bit-counters,pc-table)
  swift build "${options[@]}"
  mkdir -p "$home"
  cp "$(swift build "${options[@]}" --show-bin-path)/Fuzz" "$home/"
  exit
fi

corpus=$2
minutes=$3
export FUZZ_TARGET=${corpus%%-*}
export ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1
export SWIFT_BACKTRACE=enable=no
chmod +x "$home/Fuzz"
mkdir -p "$home/corpus" "$home/found"
limits=(-timeout=30 -rss_limit_mb=2560 -malloc_limit_mb=1024 -max_len=400000 -len_control=0)

"$home/Fuzz" -runs=1 2>&1 | grep "inline 8-bit counters" || { echo "This build measures no coverage"; exit 1; }
"$home/Fuzz" "$home/corpus" "$home/seeds/$corpus" "${limits[@]}" -fork="$(nproc)" -ignore_crashes=1 -ignore_ooms=1 \
  -ignore_timeouts=1 -max_total_time=$((minutes * 60)) -artifact_prefix="$home/found/" 2>&1 \
  | grep -E --line-buffered "^#|ERROR|Fatal error|ORACLE|INFO: (Loaded|seed corpus)" | cut -c1-300 | awk 'NR < 40 || NR % 50 == 0 || !/^#/ { print } { last = $0 } END { print last }'

echo "== Failures"
cd "$home/found"
for input in crash-* oom-* timeout-*; do
  [ -f "$input" ] || continue
  log=$("$home/Fuzz" "${limits[@]}" "$input" 2>&1 || true)
  echo "$log" > "$input.log"
  # The message, or else the first frame of our own code.
  what=$(echo "$log" | grep -m1 -oE "Fatal error: .*|ERROR: libFuzzer: (timeout|out-of-memory).*" | sed 's/ differs: .*/ differs/' || echo "trap or memory error")
  where=$(echo "$log" | grep -m1 -oE "in \\\$s[0-9A-Za-z_]*(SwiftOffice|SwiftDOCX|SwiftXLSX|SwiftPPTX|OfficeCore|OfficeRender)[^ ]*" || true)
  echo "$(echo "$what $where" | cut -c1-260)|$input"
done | sort -t'|' -k1,1 | awk -F'|' '{ n[$1]++; if (!($1 in first)) first[$1] = $2 } END { for (k in n) print n[k] "x " first[k] " " k }' \
  | sort -rn | tee summary.txt
{ echo "### $corpus"; echo '```'; cat summary.txt; echo '```'; } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
[ ! -s summary.txt ]
