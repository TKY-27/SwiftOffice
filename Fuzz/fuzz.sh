#!/bin/bash
# fuzz.sh build [debug]            builds the fuzzer (Linux only: Apple's toolchain has no libFuzzer)
# fuzz.sh short                    runs a fixed, small number of inputs on every folder in seeds/
# fuzz.sh run <corpus> <minutes>   fuzzes, reports each kind of failure once and fails if there is one
# fuzz.sh coverage                 replays every folder in corpora/ and prints the lines of the library that each one reaches
# All files are in $FUZZ_HOME, by default /tmp/fuzz. `run` expects the folder `seeds` there and leaves `corpus` and `found`.
set -euo pipefail
cd "$(dirname "$0")"
export home=${FUZZ_HOME:-/tmp/fuzz}

if [ "$1" = build ]; then
  # The default of -sanitize=fuzzer is a kind of coverage that libFuzzer no longer reads, so this names the kind.
  options=(-c "${2:-release}" --sanitize=address -Xswiftc -sanitize=fuzzer -Xswiftc -enable-testing -Xswiftc -DLIBFUZZER
    -Xswiftc -sanitize-coverage=edge,trace-cmp,inline-8bit-counters,pc-table)
  swift build "${options[@]}"
  mkdir -p "$home"
  cp "$(swift build "${options[@]}" --show-bin-path)/Fuzz" "$home/"
  exit
fi

if [ "$1" = coverage ]; then
  options=(-c release -Xswiftc -enable-testing -Xswiftc -profile-generate -Xswiftc -profile-coverage-mapping --scratch-path "$home/coverage")
  swift build "${options[@]}"
  replay=$(swift build "${options[@]}" --show-bin-path)/Fuzz
  for folder in "$home"/corpora/*/; do
    name=$(basename "$folder")
    # In groups, because a run that crashes or takes too long records nothing.
    find "$folder" -type f -print0 | FUZZ_TARGET=${name%%-*} LLVM_PROFILE_FILE="$home/profiles/$name-%p.profraw" \
      xargs -0 -n 50 -P "$(nproc)" timeout 300 "$replay" > /dev/null 2>&1 || true
    llvm-profdata merge -sparse "$home/profiles/$name"-*.profraw -o "$home/profiles/$name.profdata"
    llvm-cov export -summary-only "$replay" -instr-profile "$home/profiles/$name.profdata" > "$home/profiles/$name.json"
  done
  python3 -I coverage.py "$home"/profiles/*.json | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
  exit
fi

# With a fake stack, the formula engine could not measure how much of the real one it has used.
export ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1:detect_stack_use_after_return=0
export SWIFT_BACKTRACE=enable=no
chmod +x "$home/Fuzz"
mkdir -p "$home/found"
limits=(-timeout=60 -rss_limit_mb=2560 -malloc_limit_mb=1024 -max_len=400000 -len_control=0)
FUZZ_TARGET=xml "$home/Fuzz" -runs=1 2>&1 | grep "inline 8-bit counters" || { echo "This build measures no coverage"; exit 1; }

if [ "$1" = short ]; then
  short() {
    name=$(basename "$1")
    if FUZZ_TARGET=${name%%-*} "$home/Fuzz" "$1" "${@:2}" -seed=1 -runs=1500 -max_total_time=40 \
      -artifact_prefix="$home/found/$name-" > "$home/$name.log" 2>&1; then
      echo "$name: $(tail -1 "$home/$name.log")"
    else
      echo "$name FAILED"; tail -40 "$home/$name.log"; return 1
    fi
  }
  export -f short
  find "$home/seeds" -mindepth 1 -type d -print0 | xargs -0 -P "$(nproc)" -I{} bash -c 'short "$@"' short {} "${limits[@]}"
  exit
fi

corpus=$2
minutes=$3
export FUZZ_TARGET=${corpus%%-*}
mkdir -p "$home/corpus"
if [ "$corpus" = text ]; then limits+=(-dict="$home/seeds/words.dict"); fi
"$home/Fuzz" "$home/corpus" "$home/seeds/$corpus" "${limits[@]}" -fork="$(nproc)" -ignore_crashes=1 -ignore_ooms=1 \
  -ignore_timeouts=1 -max_total_time=$((minutes * 60)) -artifact_prefix="$home/found/" 2>&1 \
  | grep -E --line-buffered "^#|ERROR|Fatal error|ORACLE|INFO: (Loaded|seed corpus)" | cut -c1-300 \
  | awk 'NR < 40 || NR % 50 == 0 || !/^#/ { print } { last = $0 } END { print last }' || true

echo "== Failures"
cd "$home/found"
for input in crash-* oom-* timeout-*; do
  [ -f "$input" ] || continue
  log=$("$home/Fuzz" "${limits[@]}" "$input" 2>&1 || true)
  echo "$log" > "$input.log"
  # The message, or else the first frame of our own code.
  what=$(echo "$log" | grep -m1 -oE "Fatal error: .*|ERROR: libFuzzer: (timeout|out-of-memory).*" \
    | sed 's/ differs: .*/ differs/; s/ gives .*/ gives another value/; s/ for key: .*//' || true)
  where=$(echo "$log" | grep -m1 -oE "in \\\$s[0-9A-Za-z_]*(SwiftOffice|SwiftDOCX|SwiftXLSX|SwiftPPTX|OfficeCore|OfficeRender)[^ ]*" || true)
  echo "$(echo "${what:-trap or memory error} $where" | cut -c1-260)|$input"
done | sort -t'|' -k1,1 | awk -F'|' '{ n[$1]++; if (!($1 in first)) first[$1] = $2 } END { for (k in n) print n[k] "x " first[k] " " k }' \
  | sort -rn | tee summary.txt
{ echo "### $corpus"; echo '```'; cat summary.txt; echo '```'; } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
[ ! -s summary.txt ]
