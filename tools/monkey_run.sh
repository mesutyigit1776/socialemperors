#!/usr/bin/env bash
# Plays the exported Linux build of the Godot port with random mouse and key
# events (a "monkey") on a virtual display, and looks for faults: the process
# dies, the log has script or engine errors, or the screen is frozen.
#
#   tools/monkey_run.sh --build <exported executable> --data <data folder> --out <folder>
#       [--minutes N] [--seed S] [--display :79] [--advanced-save <save>] [--tutorial-minutes M]
#
# 1. It starts Xvfb (1280x800), starts the game with a separate HOME, types a
#    player name on the start screen and presses Start.
# 2. For the first --tutorial-minutes (default 3) the monkey plays the new
#    empire with its tutorial. Then it stops the game and goes on with
#    --advanced-save (a save of a long run, so that the windows of higher
#    levels open), or, without it, with the new empire with the tutorial marked
#    as finished in its save. The game restarts with --village <save>.
# 3. The monkey clicks (more on the HUD and the map), drags, scrolls and presses
#    keys until the time ends. It presses Escape and clicks the close buttons
#    of windows now and then, and more when the screen did not change.
# 4. Every 30 s it takes a screenshot and checks: the process is alive, the log
#    has no new "SCRIPT ERROR" or "ERROR:" lines (the audio driver errors and
#    the leaks at the exit are ignored), and the screen changed in the last 2
#    minutes. A fault keeps the log and the last 4 screenshots in
#    <out>/faults/. A dead game is started again on the same save.
#
# The first screenshot of each new kind of screen is kept in <out>/screens/.
# The exit code is the number of faults. Needs Xvfb, xdotool, ImageMagick
# (import) and python3 with PIL.

set -u
build=""; data=""; out=""; minutes=10; seed=1; display=":79"; advanced=""; tutorial_minutes=3
while [ $# -gt 0 ]; do
	case "$1" in
		--build) build="$2"; shift 2 ;;
		--data) data="$2"; shift 2 ;;
		--out) out="$2"; shift 2 ;;
		--minutes) minutes="$2"; shift 2 ;;
		--seed) seed="$2"; shift 2 ;;
		--display) display="$2"; shift 2 ;;
		--advanced-save) advanced="$2"; shift 2 ;;
		--tutorial-minutes) tutorial_minutes="$2"; shift 2 ;;
		*) echo "Unknown option $1" >&2; exit 2 ;;
	esac
done
if [ -z "$build" ] || [ -z "$data" ] || [ -z "$out" ]; then
	echo "Give --build, --data and --out." >&2
	exit 2
fi
mkdir -p "$out"
out="$(cd "$out" && pwd)"
build="$(cd "$(dirname "$build")" && pwd)/$(basename "$build")"
rm -rf "$out/home" "$out/shots" "$out/screens" "$out/faults" "$out/game.log"
mkdir -p "$out/home" "$out/shots" "$out/screens" "$out/faults"
export DISPLAY="$display"
RANDOM=$seed

faults=0; clicks=0; shot_no=0; shot_file=""; log_lines=0; game_pid=0; last_md5=""; same_since=0
declare -A seen_errors
screen_signatures="$out/signatures.txt"
: > "$screen_signatures"
save_dir="$out/home/.local/share/SocialEmpires/saves"
current_save=""

now() { date +%s; }
rnd() { echo $(( (RANDOM * 32768 + RANDOM) % $1 )); }
say() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$out/monkey.log"; }

start_display() {
	if ! xdotool getdisplaygeometry > /dev/null 2>&1; then
		Xvfb "$display" -screen 0 1280x800x24 > /dev/null 2>&1 &
		for _ in $(seq 1 20); do
			xdotool getdisplaygeometry > /dev/null 2>&1 && break
			sleep 0.5
		done
	fi
}

start_game() {
	local extra=()
	[ -n "${1:-}" ] && extra=(-- --village "$1")
	# exec: the subshell becomes the game, so that $! is the process of the game.
	(cd "$(dirname "$build")" && exec env HOME="$out/home" XDG_DATA_HOME="$out/home/.local/share" SE_DATA_DIR="$data" \
		"$build" "${extra[@]}" >> "$out/game.log" 2>&1) &
	game_pid=$!
	say "game started, pid $game_pid ${1:+on $1}"
	sleep 14
}

stop_game() {
	if kill -0 "$game_pid" 2> /dev/null; then
		kill "$game_pid" 2> /dev/null
		for _ in $(seq 1 20); do kill -0 "$game_pid" 2> /dev/null || break; sleep 0.5; done
		kill -9 "$game_pid" 2> /dev/null
	fi
}

# Takes a screenshot into $shot_file. It does not run in a subshell, so that the counter counts.
shot() {
	shot_no=$((shot_no + 1))
	shot_file="$(printf '%s/shots/shot_%05d.png' "$out" "$shot_no")"
	import -window root "$shot_file" 2> /dev/null
	# keep only the last 6 screenshots
	ls -1 "$out/shots" | head -n -6 | while read -r old; do rm -f "$out/shots/$old"; done
}

record_fault() {
	local kind="$1" text="$2"
	faults=$((faults + 1))
	local dir
	dir="$(printf '%s/faults/%03d_%s' "$out" "$faults" "$kind")"
	mkdir -p "$dir"
	echo "$text" > "$dir/what.txt"
	tail -n 200 "$out/game.log" > "$dir/game_log_tail.txt"
	ls -1 "$out/shots" | tail -n 4 | while read -r f; do cp "$out/shots/$f" "$dir/"; done
	say "FAULT $kind: $text"
}

# New kind of screen: compares a 16x10 grey thumbnail with the ones seen so far.
classify() {
	python3 -W ignore - "$1" "$screen_signatures" "$out/screens" <<'EOF'
import sys, shutil
from PIL import Image
path, sigs, folder = sys.argv[1:4]
image = Image.open(path).convert("L").resize((16, 10))
vector = list(image.getdata())
known = [list(map(int, line.split())) for line in open(sigs) if line.strip()]
for other in known:
	if sum(abs(a - b) for a, b in zip(vector, other)) < 16 * 10 * 14:
		sys.exit(0)
with open(sigs, "a") as handle:
	handle.write(" ".join(map(str, vector)) + "\n")
shutil.copy(path, f"{folder}/screen_{len(known) + 1:03d}.png")
print("new screen", len(known) + 1)
EOF
}

# The errors that the engine prints at every start or exit are not faults.
scan_log() {
	local total new line key
	total="$(wc -l < "$out/game.log")"
	[ "$total" -le "$log_lines" ] && return
	new="$(tail -n +"$((log_lines + 1))" "$out/game.log" | grep -E '^(SCRIPT ERROR|ERROR|USER ERROR)' \
		| grep -v -E 'status < 0|resources still in use at exit|ObjectDB instances were leaked|ALSA|audio drivers failed' || true)"
	log_lines="$total"
	[ -z "$new" ] && return
	while IFS= read -r line; do
		key="$(echo "$line" | cut -c1-120)"
		if [ -z "${seen_errors[$key]:-}" ]; then
			seen_errors[$key]=1
			record_fault "log_error" "$line"
		fi
	done <<< "$new"
}

check() {
	if ! kill -0 "$game_pid" 2> /dev/null; then
		record_fault "process_died" "the game process $game_pid is not running"
		start_game "$current_save"
		return
	fi
	scan_log
	local file md5 result
	shot
	file="$shot_file"
	md5="$(md5sum < "$file" | cut -d' ' -f1)"
	if [ "$md5" = "$last_md5" ]; then
		same_since=$((same_since + 30))
	else
		same_since=0
	fi
	last_md5="$md5"
	if [ "$same_since" -ge 120 ]; then
		record_fault "frozen" "the screen did not change for $same_since seconds while the monkey sent $clicks events"
		same_since=0
		window_escape
	fi
	result="$(classify "$file")"
	[ -n "$result" ] && say "$result (after $clicks events)"
}

# Buttons of the HUD at 1280x800 (see the screenshots of the port), and the places of the close buttons of windows.
hud_points=("1033 688" "998 753" "998 753" "1065 753" "1033 688" "880 92" "1030 85" "730 38" "927 688" "927 750" "998 753" "1065 753" "232 740" "365 740" "480 740" "590 740" "700 740" "810 740" "885 693" "885 750"
	"50 190" "45 288" "55 570" "230 612" "300 590" "1255 530" "1255 610" "1255 585" "570 82" "520 82" "1030 42" "1260 178" "1250 690" "930 90" "880 92" "300 80" "560 40")
close_points=("1075 78" "1008 130" "1012 153" "1000 130" "960 140" "900 120" "1040 160" "850 170" "640 640" "1180 120" "700 600" "560 560")
keys=(space Escape a d w s 1 2 3 4 5 6 g b Up Down Left Right Return Tab plus minus)

window_escape() {
	xdotool key Escape
	for p in "${close_points[@]}"; do
		xdotool mousemove ${p} click 1
		sleep 0.15
		clicks=$((clicks + 1))
	done
}

monkey_event() {
	local kind x y x2 y2 p
	kind="$(rnd 100)"
	if [ "$kind" -lt 36 ]; then
		x=$((120 + $(rnd 1040))); y=$((70 + $(rnd 590)))
		xdotool mousemove "$x" "$y" click 1
	elif [ "$kind" -lt 58 ]; then
		p=(${hud_points[$(rnd ${#hud_points[@]})]})
		xdotool mousemove "${p[0]}" "${p[1]}" click 1
		# A button of the HUD often opens a window: click about in it before it is closed.
		if [ "$(rnd 100)" -lt 60 ]; then
			sleep 0.6
			for _ in $(seq 1 $((2 + $(rnd 5)))); do
				xdotool mousemove $((300 + $(rnd 700))) $((150 + $(rnd 500))) click 1
				clicks=$((clicks + 1))
				sleep 0.4
			done
		fi
	elif [ "$kind" -lt 66 ]; then
		x=$((200 + $(rnd 880))); y=$((120 + $(rnd 500)))
		x2=$((x + $(rnd 400) - 200)); y2=$((y + $(rnd 300) - 150))
		xdotool mousemove "$x" "$y" mousedown 1 sleep 0.1 mousemove "$x2" "$y2" sleep 0.1 mouseup 1
	elif [ "$kind" -lt 74 ]; then
		x=$((200 + $(rnd 880))); y=$((120 + $(rnd 500)))
		xdotool mousemove "$x" "$y"
		for _ in $(seq 1 $((1 + $(rnd 4)))); do xdotool click $((4 + $(rnd 2))); done
	elif [ "$kind" -lt 82 ]; then
		xdotool key "${keys[$(rnd ${#keys[@]})]}"
	elif [ "$kind" -lt 86 ]; then
		x=$((120 + $(rnd 1040))); y=$((70 + $(rnd 590)))
		xdotool mousemove "$x" "$y" click 3
	elif [ "$kind" -lt 90 ]; then
		x=$((120 + $(rnd 1040))); y=$((70 + $(rnd 590)))
		xdotool mousemove "$x" "$y" click --repeat 2 --delay 120 1
	elif [ "$kind" -lt 95 ]; then
		p=(${close_points[$(rnd ${#close_points[@]})]})
		xdotool mousemove "${p[0]}" "${p[1]}" click 1
	else
		# The button of the tutorial box and the middle of the screen.
		xdotool mousemove 616 302 click 1
	fi
	clicks=$((clicks + 1))
}

play_until() {
	local end="$1" next_check
	next_check=$(( $(now) + 30 ))
	local since_escape=0
	while [ "$(now)" -lt "$end" ]; do
		monkey_event
		since_escape=$((since_escape + 1))
		if [ "$since_escape" -ge 25 ]; then
			since_escape=0
			xdotool key Escape
		fi
		sleep "0.$((1 + $(rnd 4)))"
		if [ "$(now)" -ge "$next_check" ]; then
			next_check=$(( $(now) + 30 ))
			check
		fi
	done
}

start_display
say "monkey run seed=$seed minutes=$minutes build=$build data=$data"
start_game ""
# The start screen: the name field, then Start.
xdotool mousemove 600 535 click 1
sleep 0.5
xdotool type --delay 80 "Monkey$seed"
sleep 0.5
xdotool mousemove 860 535 click 1
sleep 12
current_save="$(ls -1t "$save_dir"/*.save.json 2> /dev/null | head -1)"
say "new empire save: ${current_save:-none}"
start_time="$(now)"
end_time=$((start_time + minutes * 60))
phase1_end=$((start_time + tutorial_minutes * 60))
[ "$phase1_end" -gt "$end_time" ] && phase1_end="$end_time"
check
play_until "$phase1_end"

if [ "$phase1_end" -lt "$end_time" ] && [ -n "$current_save" ]; then
	say "phase 2: the new empire has played $tutorial_minutes minutes"
	stop_game
	if [ -n "$advanced" ]; then
		cp "$advanced" "$save_dir/advanced.save.json"
		current_save="$save_dir/advanced.save.json"
	else
		python3 - "$current_save" <<'EOF'
import json, sys
path = sys.argv[1]
save = json.load(open(path))
save["playerInfo"]["completed_tutorial"] = "31"
json.dump(save, open(path, "w"), indent="\t")
EOF
	fi
	log_lines="$(wc -l < "$out/game.log")"
	start_game "$current_save"
	check
	play_until "$end_time"
fi

say "end: $clicks events, $shot_no screenshots, $(wc -l < "$screen_signatures") kinds of screen, $faults faults"
check
stop_game
echo "events=$clicks screenshots=$shot_no screens=$(wc -l < "$screen_signatures") faults=$faults" > "$out/summary.txt"
exit "$faults"
