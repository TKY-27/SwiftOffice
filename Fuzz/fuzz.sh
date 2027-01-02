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
    -Xswiftc "-sanitize-coverage=edge,trace-cmp,inline-8bit-counters,pc-table")
  swift build "${options[@]}"
  mkdir -p "$home"
  cp "$(swift build "${options[@]}" --show-bin-path)/Fuzz" "$home/"
  exit
fi

if [ "$1" = coverage ]; then
  options=(-c release -Xswiftc -enable-testing -Xswiftc -profile-generate -Xswiftc -profile-coverage-mapping --scratch-path "$home/coverage")
  swift build "${options[@]}"
  replay=$(swift build "${options[@]}" --show-bin-path)/Fuzz
  python3 -I coverage.py --replay "$replay" "$home" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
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
      -artifact_prefix="$home/found/$name-" > "$home/$name.log" 2>&1 &&
        grep -Eq '^Done [1-9][0-9]* runs in ' "$home/$name.log"; then
      echo "$name: $(tail -1 "$home/$name.log")"
    else
      echo "$name FAILED"; tail -40 "$home/$name.log"; return 1
    fi
  }
  export -f short
  compgen -G "$home/seeds/*/" > /dev/null || { echo "No seed directories"; exit 1; }
  find "$home/seeds" -mindepth 1 -type d -print0 | xargs -0 -P "$(nproc)" -I{} bash -c 'short "$@"' short {} "${limits[@]}"
  exit
fi

corpus=$2
minutes=$3
[[ "$minutes" =~ ^[1-9][0-9]*$ ]] || { echo "Expected positive minutes"; exit 1; }
export FUZZ_TARGET=${corpus%%-*}
mkdir -p "$home/corpus"
if [ "$corpus" = text ]; then limits+=(-dict="$home/seeds/words.dict"); fi
log="$home/$corpus.log"
status=0
"$home/Fuzz" "$home/corpus" "$home/seeds/$corpus" "${limits[@]}" -fork="$(nproc)" -ignore_crashes=0 -ignore_ooms=0 \
  -ignore_timeouts=0 -max_total_time=$((minutes * 60)) -artifact_prefix="$home/found/" 2>&1 \
  | tee "$log" | awk '!/^#/ || NR < 40 || NR % 50 == 0 { print substr($0, 1, 300) }' || status=$?

# In fork mode the final exit status alone says nothing about how many inputs ran.
if (( status != 0 )) || ! grep -Eq '^#[1-9][0-9]*: cov:' "$log" ||
    ! grep -q '^INFO: exiting: 0 ' "$log" ||
    grep -Eq 'ERROR:|Fatal error|ORACLE:|runtime error:|child was interrupted|out-of-memory|Killed|oom/timeout/crash: [0-9/]*[1-9]' "$log"; then
  echo "$corpus: abnormal or empty fuzz run (exit $status)"
  cp "$log" "$home/found/run.log"
  status=1
fi

cd "$home/found"
echo "== Slow units"
for input in slow-unit-*; do
  [[ "$input" != *.log && -f "$input" ]] || continue
  echo "$input"
done

echo "== Failures"
for input in crash-* oom-* timeout-*; do
  [[ "$input" != *.log ]] || continue
  [ -f "$input" ] || continue
  replay_status=0
  "$home/Fuzz" "${limits[@]}" "$input" > "$input.log" 2>&1 || replay_status=$?
  # A non-reproducible artifact is still a failure.
  what=$(sed -nE '/Fatal error: |ERROR: libFuzzer: /{s/ differs: .*/ differs/; s/ gives .*/ gives another value/; s/ for key: .*//; p; q;}' "$input.log")
  where=$(awk '/in \$s[0-9A-Za-z_]*(SwiftOffice|SwiftDOCX|SwiftXLSX|SwiftPPTX|OfficeCore|OfficeRender)/ {print; exit}' "$input.log")
  echo "$(echo "${what:-replay exit $replay_status} $where" | cut -c1-260)|$input"
done | sort -t'|' -k1,1 | awk -F'|' '{ n[$1]++; if (!($1 in first)) first[$1] = $2 } END { for (k in n) print n[k] "x " first[k] " " k }' \
  | sort -rn | tee summary.txt
{
  echo "### $corpus"
  if (( status != 0 )); then echo "Abnormal or empty run. See run.log in the failure artifact."; fi
  echo '```'; cat summary.txt; echo '```'
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
(( status == 0 )) && [ ! -s summary.txt ]
