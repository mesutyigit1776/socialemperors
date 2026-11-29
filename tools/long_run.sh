#!/usr/bin/env bash
# Runs godot/checks/long_run.gd for several seeds, each in its own Godot process,
# and reports the faults: a non-zero exit code, a crash, SCRIPT ERROR or ERROR
# lines in the output, and the FAULT lines of the run itself.
#
#   tools/long_run.sh --data <data folder> --out <folder> --seeds "1 2 3" [--save <file>]
#                     [--minutes N | --actions N] [--jobs J] [--every K] [--no-boost]
#
# Each seed writes <out>/seed_<N>/ with run.log, actions.log, last_good.save.json,
# the bad_<action>.save.json files and final.save.json. The exit code is the
# number of seeds with a fault. Run it from the repository root.

set -u
data=""; out=""; seeds="1"; save=""; minutes=""; actions=""; jobs=2; every=""; boost=""
while [ $# -gt 0 ]; do
	case "$1" in
		--data) data="$2"; shift 2 ;;
		--out) out="$2"; shift 2 ;;
		--seeds) seeds="$2"; shift 2 ;;
		--save) save="$2"; shift 2 ;;
		--minutes) minutes="$2"; shift 2 ;;
		--actions) actions="$2"; shift 2 ;;
		--jobs) jobs="$2"; shift 2 ;;
		--every) every="$2"; shift 2 ;;
		--no-boost) boost="--no-boost"; shift ;;
		*) echo "Unknown option $1" >&2; exit 2 ;;
	esac
done
if [ -z "$data" ] || [ -z "$out" ]; then
	echo "Give --data and --out." >&2
	exit 2
fi
godot_bin="${GODOT:-godot}"
project="$(cd "$(dirname "$0")/.." && pwd)/godot"
mkdir -p "$out"
out="$(cd "$out" && pwd)"

run_seed() {
	local seed="$1" dir="$out/seed_$1"
	rm -rf "$dir"; mkdir -p "$dir"
	local extra=()
	[ -n "$save" ] && extra+=(--save "$save")
	[ -n "$minutes" ] && extra+=(--minutes "$minutes")
	[ -n "$actions" ] && extra+=(--actions "$actions")
	[ -n "$every" ] && extra+=(--every "$every")
	[ -n "$boost" ] && extra+=("$boost")
	"$godot_bin" --headless --path "$project" --script res://checks/long_run.gd -- \
		--data "$data" --seed "$seed" --out "$dir" "${extra[@]}" > "$dir/run.log" 2>&1
	echo $? > "$dir/exit_code"
}
export -f run_seed
export data out save minutes actions every boost godot_bin project

printf '%s\n' $seeds | xargs -P "$jobs" -I{} bash -c 'run_seed {}'

bad=0
for seed in $seeds; do
	dir="$out/seed_$seed"
	code="$(cat "$dir/exit_code" 2>/dev/null || echo missing)"
	# The engine reports leaked objects and resources at every exit; they are not faults.
	engine_errors="$(grep -E '^(SCRIPT ERROR|ERROR|USER ERROR|Segmentation|Aborted|Crash)|handle_crash' "$dir/run.log" \
		| grep -v -E 'resources still in use at exit|ObjectDB instances were leaked' | sort | uniq -c | sort -rn | head -20)"
	faults="$(grep -c '^FAULT ' "$dir/run.log")"
	level="$(grep -E '^  level ' "$dir/run.log" | tail -1 | cut -c1-200)"
	if [ "$code" != "0" ] || [ -n "$engine_errors" ] || [ "$faults" != "0" ]; then
		bad=$((bad + 1))
		echo "seed $seed: exit=$code faults=$faults"
		[ -n "$engine_errors" ] && echo "$engine_errors" | sed 's/^/    /'
		grep '^FAULT ' "$dir/run.log" | cut -c1-300 | sed 's/^/    /'
	else
		echo "seed $seed: ok"
	fi
	[ -n "$level" ] && echo "    $level"
done
echo "$bad of $(echo $seeds | wc -w) seeds had faults"
exit "$bad"
