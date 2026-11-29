#!/usr/bin/env python3
"""Checks that the Python server accepts saves, with the real server.

For each save the tool starts server.py in a scratch copy of the code (the
real saves/ folder is never used), puts the saves into the scratch saves/
folder, and requests what the Flash client requests at login: the login form,
the play page, get_player_info.php (the player, the second town and a visit to
another player), get_public_player_info.php and get_game_config.php. It checks
the HTTP status and the answer, compares the answer with the save, and checks
whether the server rewrote the save file when it loaded it.

  tools/server_save_check.py [--scratch DIR] [--keep] [--report FILE] [SAVE.json | DIR ...]

Without arguments it checks villages/*.json. A directory is searched for
*.json files (the saves of tools/long_run.sh: seed_*/last_good.save.json,
final.save.json and bad_*.save.json). The exit code is the number of saves
with a problem. Needs the requirements of the server (flask, jsonpatch).

A save that the server refuses is "REFUSED". A change that the server makes
to the data of the player (items, resources, level, units) is "CHANGED"; the
changes that the server makes by design (times, shield, migration defaults)
are listed under "server edits".
"""

import argparse
import collections
import hashlib
import hmac
import http.cookiejar
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SERVER_KEY = "3m0d3pwiupoetn7ysa02"
BASE = "/dynamic.flash1.dev.socialpoint.es/appsfb/socialempiresdev/srvempires/"
GAME_VERSION = "SocialEmpires1.4.07sec_fixed.swf"
CODE_FOLDERS = ["config", "villages", "templates", "stub", "mods"]


class NoRedirect(urllib.request.HTTPRedirectHandler):
	def redirect_request(self, *args, **kwargs):
		return None


def free_port():
	with socket.socket() as sock:
		sock.bind(("127.0.0.1", 0))
		return sock.getsockname()[1]


def read_save(path):
	try:
		with open(path) as handle:
			data = json.load(handle)
	except (OSError, ValueError) as error:
		return None, f"not valid JSON: {error}"
	if not isinstance(data, dict) or not all(key in data for key in ("playerInfo", "maps", "privateState")):
		return None, "not a save (no playerInfo, maps or privateState)"
	return data, ""


def collect_files(arguments):
	files = []
	if not arguments:
		folder = os.path.join(REPO, "villages")
		return sorted(os.path.join(folder, name) for name in os.listdir(folder) if name.endswith(".json"))
	for argument in arguments:
		if os.path.isdir(argument):
			for root, folders, names in os.walk(argument):
				# The runs of tools/long_run.sh keep a copy of the neighbour villages; they are not saves of the run.
				folders[:] = [folder for folder in folders if folder != "neighbours"]
				for name in sorted(names):
					if name.endswith(".json") and not name.startswith("."):
						files.append(os.path.join(root, name))
		else:
			files.append(argument)
	return files


def make_scratch(parent, port):
	scratch = tempfile.mkdtemp(prefix="server_check_", dir=parent)
	for name in os.listdir(REPO):
		path = os.path.join(REPO, name)
		if name.endswith(".py") or name == "server_config.json":
			shutil.copy2(path, scratch)
	for folder in CODE_FOLDERS:
		if os.path.isdir(os.path.join(REPO, folder)):
			shutil.copytree(os.path.join(REPO, folder), os.path.join(scratch, folder))
	# The server only serves the game files from assets/; the login requests do not need them.
	os.symlink(os.path.join(REPO, "assets"), os.path.join(scratch, "assets"))
	config_path = os.path.join(scratch, "server_config.json")
	with open(config_path) as handle:
		config = json.load(handle)
	config["server"]["port"] = port
	config["server"]["write_logs"] = False
	with open(config_path, "w") as handle:
		json.dump(config, handle, indent="\t")
	os.mkdir(os.path.join(scratch, "saves"))
	return scratch


def canonical(value):
	return json.dumps(value, sort_keys=True)


def diff(a, b, path="", out=None, depth=0):
	"""Lists the paths where the JSON values a and b differ."""
	if out is None:
		out = []
	if isinstance(a, dict) and isinstance(b, dict):
		for key in sorted(set(a) | set(b), key=str):
			if key not in a:
				out.append(f"{path}/{key}: added by the server")
			elif key not in b:
				out.append(f"{path}/{key}: removed by the server")
			else:
				diff(a[key], b[key], f"{path}/{key}", out, depth + 1)
	elif isinstance(a, list) and isinstance(b, list) and path.endswith("items"):
		# The workers of a building ("si") are neighbours; the server removes those that it does not know
		# (the mock neighbours of the port), see engine.check_si_buildings(). That is an edit, not a change of the items.
		strip = lambda entries: [[value for value in entry[:7]] + [{k: v for k, v in entry[7].items() if k != "si"}] + entry[8:] if len(entry) > 7 and isinstance(entry[7], dict) else entry for entry in entries]
		if canonical(strip(a)) != canonical(strip(b)):
			a, b = strip(a), strip(b)
			only_a = list((collections.Counter(canonical(x) for x in a) - collections.Counter(canonical(x) for x in b)).elements())
			only_b = list((collections.Counter(canonical(x) for x in b) - collections.Counter(canonical(x) for x in a)).elements())
			out.append(f"{path}: the item list changed ({len(a)} items before, {len(b)} after; {len(only_a)} only in the save, {len(only_b)} only in the answer)")
			for text in only_a[:4]:
				out.append(f"{path}: only in the save: {text[:150]}")
			for text in only_b[:4]:
				out.append(f"{path}: only in the answer: {text[:150]}")
		elif canonical(a) != canonical(b):
			out.append(f"{path[:-5]}/social-building-workers: changed (by design: the server drops unknown neighbours)")
	elif isinstance(a, list) and isinstance(b, list) and len(a) == len(b):
		for index, (x, y) in enumerate(zip(a, b)):
			diff(x, y, f"{path}[{index}]", out, depth + 1)
	elif isinstance(a, list) and isinstance(b, list):
		out.append(f"{path}: the list has {len(a)} entries before, {len(b)} after")
	elif a != b and not (isinstance(a, (int, float)) and isinstance(b, (int, float)) and a == b):
		out.append(f"{path}: {str(a)[:40]} -> {str(b)[:40]}")
	return out


# The values that the server may change by design, as the data of the player; see version.py and
# engine.save_reset_stuff(). Everything else that changes is reported as a change of the data of the player.
# The gold (coins) is not here: the server adds the reward of a goal that a save has completed without its
# reward, and fills boughtUnits, when it loads a save (version.py _fix_goal_softlocks, fix_bought_units).
PLAYER_DATA = re.compile(r"^/(map/(items|wood|stone|food|level|xp|expansions|race|skin)|playerInfo/(pid|name|cash)|privateState/(magics|unlockedQuestIndex|questsRank))")


class Checker:
	def __init__(self, base_url):
		self.base = base_url
		self.jar = http.cookiejar.CookieJar()
		self.opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.jar), NoRedirect)

	def request(self, path, form=None):
		data = urllib.parse.urlencode(form).encode() if form is not None else None
		try:
			with self.opener.open(urllib.request.Request(self.base + path, data=data), timeout=60) as response:
				return response.status, response.read().decode("utf-8", "replace")
		except urllib.error.HTTPError as error:
			return error.code, error.read().decode("utf-8", "replace")

	def login(self, pid):
		self.jar.clear()
		return self.request("/", {"USERID": pid, "GAMEVERSION": GAME_VERSION, "RUNNER": "RUFFLE"})

	def info(self, pid, extra=None):
		form = {"USERID": pid, "user_key": "key", "language": "en", "client_id": "client"}
		form.update(extra or {})
		return self.request(BASE + "get_player_info.php", form)


def parse_payload(text):
	"""Checks the HMAC of an answer of the server and returns its JSON."""
	if ";" not in text:
		return None, "the answer has no hash"
	digest, payload = text.split(";", 1)
	expected = hmac.new(SERVER_KEY.encode(), payload.encode(), hashlib.sha256).hexdigest()
	if digest != expected:
		return None, "the hash of the answer is wrong"
	try:
		return json.loads(payload), ""
	except ValueError as error:
		return None, f"the answer is not JSON: {error}"


def check_batch(files, scratch_parent, keep, verbose):
	"""files: list of (path, save, pid) with different pids. Returns the results by path."""
	port = free_port()
	scratch = make_scratch(scratch_parent, port)
	results = {path: {"problems": [], "edits": []} for path, _, _ in files}
	for path, save, pid in files:
		shutil.copyfile(path, os.path.join(scratch, "saves", f"{pid}.save.json"))
	before = {pid: open(os.path.join(scratch, "saves", f"{pid}.save.json"), "rb").read() for _, _, pid in files}
	log_path = os.path.join(scratch, "server.log")
	log = open(log_path, "w")
	env = dict(os.environ, PYTHONUNBUFFERED="1")
	server = subprocess.Popen([sys.executable, "server.py"], cwd=scratch, stdout=log, stderr=subprocess.STDOUT, env=env)
	try:
		checker = Checker(f"http://127.0.0.1:{port}")
		deadline = time.time() + 120
		started = False
		while time.time() < deadline and server.poll() is None:
			try:
				with socket.create_connection(("127.0.0.1", port), timeout=1):
					started = True
					break
			except OSError:
				time.sleep(0.5)
		if not started:
			log.flush()
			text = open(log_path).read()[-1500:]
			for path, _, _ in files:
				results[path]["problems"].append("REFUSED: the server did not start with this save: " + text.replace("\n", " | "))
			return results
		time.sleep(0.5)
		status, text = checker.request(BASE + "get_game_config.php", {"USERID": files[0][2], "user_key": "key", "language": "en"})
		config, error = parse_payload(text) if status == 200 else (None, f"HTTP {status}")
		if config is None:
			for path, _, _ in files:
				results[path]["problems"].append(f"the game configuration was not served: {error}")
		for index, (path, save, pid) in enumerate(files):
			problems = results[path]["problems"]
			edits = results[path]["edits"]
			status, text = checker.login(pid)
			if status not in (200, 302):
				problems.append(f"REFUSED: login gave HTTP {status}")
				continue
			status, text = checker.request("/play/ruffle")
			if status != 200:
				problems.append(f"REFUSED: the play page gave HTTP {status} (302 means the server does not know the player)")
				continue
			for town, map_data in enumerate(save["maps"]):
				status, text = checker.info(pid, {"map": str(town)})
				if status != 200:
					problems.append(f"REFUSED: get_player_info for town {town} gave HTTP {status}: {text[:200]!r}")
					continue
				answer, error = parse_payload(text)
				if answer is None:
					problems.append(f"get_player_info for town {town}: {error}")
					continue
				if answer.get("result") != "ok" or answer.get("playerInfo", {}).get("pid") != pid:
					problems.append(f"get_player_info for town {town} did not return the player: result={answer.get('result')}")
					continue
				differences = diff({"map": map_data, "playerInfo": save["playerInfo"], "privateState": save["privateState"]},
					{"map": answer["map"], "playerInfo": answer["playerInfo"], "privateState": answer["privateState"]})
				for difference in differences:
					(problems if PLAYER_DATA.match(difference) and "added by the server" not in difference else edits).append(f"town {town} {difference}")
			status, text = checker.request(BASE + "get_public_player_info.php?" + urllib.parse.urlencode({"USERID": pid, "user_key": "key", "language": "en"}))
			if status != 200:
				problems.append(f"get_public_player_info.php gave HTTP {status}")
			others = [other for _, _, other in files if other != pid]
			if others:
				status, text = checker.info(pid, {"user": others[index % len(others)]})
				if status != 200:
					problems.append(f"get_player_info of the visit to {others[index % len(others)]} gave HTTP {status}")
	finally:
		server.terminate()
		try:
			server.wait(timeout=10)
		except subprocess.TimeoutExpired:
			server.kill()
		log.close()
	server_log = open(log_path).read()
	for path, save, pid in files:
		saved = open(os.path.join(scratch, "saves", f"{pid}.save.json"), "rb").read()
		if saved != before[pid]:
			rewritten = json.loads(saved)
			changes = diff(save, rewritten)
			results[path]["edits"].append(f"the server rewrote the save file when it loaded it ({len(changes)} differences)")
			for change in changes:
				if re.match(r"^/maps\[\d+\]/(items|wood|stone|food|level|xp|expansions)", change):
					results[path]["problems"].append(f"CHANGED in the rewritten file: {change}")
				else:
					results[path]["edits"].append(f"file {change}")
		for marker in ("Player data corrupted", "Player data invalid"):
			if marker in server_log and re.search(rf"{marker} -> {re.escape(pid)}\.save\.json", server_log):
				results[path]["problems"].append(f"REFUSED: the server log says '{marker}'")
	for match in re.finditer(r"Traceback \(most recent call last\):.*?(?=\n\S|\Z)", server_log, re.S):
		for path, _, _ in files:
			results[path]["problems"].append("server traceback: " + match.group(0).strip().splitlines()[-1][:200])
		break
	for line in server_log.splitlines():
		if re.search(r"(Error|Exception)", line) and "Traceback" not in line and "[LOGIN]" not in line:
			for path, _, _ in files:
				results[path]["edits"].append("server log: " + line[:200])
			break
	if verbose:
		print(server_log[-3000:])
	if not keep:
		shutil.rmtree(scratch, ignore_errors=True)
	else:
		print(f"kept {scratch}")
	return results


def main():
	parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
	parser.add_argument("paths", nargs="*")
	parser.add_argument("--scratch", default=None, help="parent folder of the scratch copy of the server")
	parser.add_argument("--keep", action="store_true", help="keep the scratch copy")
	parser.add_argument("--report", default=None, help="write the results as JSON")
	parser.add_argument("--verbose", action="store_true")
	arguments = parser.parse_args()
	scratch_parent = arguments.scratch or tempfile.gettempdir()
	os.makedirs(scratch_parent, exist_ok=True)
	if os.path.abspath(scratch_parent).startswith(os.path.join(REPO, "saves")):
		sys.exit("The scratch folder must not be the saves folder of the repository.")

	entries = []
	unreadable = {}
	for path in collect_files(arguments.paths):
		save, error = read_save(path)
		if save is None:
			unreadable[path] = error
		else:
			entries.append((path, save, str(save["playerInfo"].get("pid"))))
	# A batch has each player id once: the server keeps one save for each id.
	batches = []
	for entry in entries:
		for batch in batches:
			if all(other[2] != entry[2] for other in batch):
				batch.append(entry)
				break
		else:
			batches.append([entry])
	results = {}
	for number, batch in enumerate(batches):
		print(f"batch {number + 1} of {len(batches)}: {len(batch)} saves", flush=True)
		results.update(check_batch(batch, scratch_parent, arguments.keep, arguments.verbose))

	bad = 0
	for path, error in unreadable.items():
		bad += 1
		print(f"BAD   {path}: {error}")
	for path, _, pid in entries:
		result = results.get(path, {"problems": ["not checked"], "edits": []})
		if result["problems"]:
			bad += 1
		print(f"{'BAD ' if result['problems'] else 'OK  '}  {path} (pid {pid})")
		for problem in result["problems"][:15]:
			print(f"        {problem}")
		if result["edits"]:
			print(f"        server edits: {len(result['edits'])}")
			for edit in result["edits"][:6]:
				print(f"          {edit}")
	print(f"{bad} of {len(entries) + len(unreadable)} saves with a problem")
	if arguments.report:
		with open(arguments.report, "w") as handle:
			json.dump({"results": results, "unreadable": unreadable}, handle, indent="\t")
	sys.exit(bad)


if __name__ == "__main__":
	main()
