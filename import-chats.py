#!/usr/bin/env python3
"""Teach Ghost Writer your writing from messages YOU typed in Claude Code chats on this Mac.
Reads ~/.claude/projects/**/*.jsonl locally, keeps only your own typed messages (no assistant
text, no tool output, no pasted blocks), drops anything that looks like a secret, and merges
the result into Ghost Writer's local voice.json. Nothing leaves this machine.
Usage: import-chats.py [--dry-run]"""
import glob, json, os, re, sys, uuid, datetime

DRY = "--dry-run" in sys.argv
SRC = os.path.expanduser("~/.claude/projects/**/*.jsonl")
OUT = os.path.expanduser("~/Library/Application Support/Ghosty/voice.json")
MAXN = 3000
SECRET = re.compile(r"(sk-[A-Za-z0-9_-]{10,}|ghp_[A-Za-z0-9]{10,}|AKIA[0-9A-Z]{12,}|xox[bap]-|eyJ[A-Za-z0-9_-]{15,}|password\s*[:=]|api[_ -]?key|secret|token\s*[:=]|-----BEGIN)", re.I)

def clean(t):
    t = re.sub(r"<pasted_content[^>]*>.*?</pasted_content[^>]*>", " ", t, flags=re.S)
    t = re.sub(r"<[a-z-]+>.*?</[a-z-]+>", " ", t, flags=re.S)   # system-reminder style blocks
    t = re.sub(r"https?://\S+", " ", t)
    t = re.sub(r"\s+", " ", t).strip()
    return t

def recordable(t):
    if not (20 <= len(t) <= 400): return False
    if SECRET.search(t): return False
    for w in t.split(" "):
        if len(w) >= 24 and "/" not in w and "." not in w and re.fullmatch(r"[\w-]+", w): return False
    if t.startswith(("/", "{", "[", "<", "$", "cd ", "git ")): return False
    return True

found = {}
for f in glob.glob(SRC, recursive=True):
    for line in open(f, errors="ignore"):
        try: o = json.loads(line)
        except Exception: continue
        if o.get("type") != "user" or o.get("isMeta") or o.get("isSidechain"): continue
        c = (o.get("message") or {}).get("content")
        if not isinstance(c, str): continue          # lists are tool results
        t = clean(c)
        if recordable(t):
            found.setdefault(t.lower(), (o.get("timestamp") or "", t))

items = sorted(found.values())
print(f"{len(items)} of your own messages qualify")
if DRY:
    for _, t in items[:5]: print(" -", t[:110])
    sys.exit(0)

existing = []
if os.path.exists(OUT):
    existing = json.load(open(OUT))
    open(OUT + ".bak", "w").write(json.dumps(existing))
have = {e["text"].lower() for e in existing}
new = []
for ts, t in items:
    if t.lower() in have: continue
    try: d = datetime.datetime.fromisoformat(ts.replace("Z", "+00:00"))
    except Exception: d = datetime.datetime.now(datetime.timezone.utc)
    new.append({"id": str(uuid.uuid4()).upper(), "date": d.strftime("%Y-%m-%dT%H:%M:%SZ"), "app": "AI chat", "text": t})
allv = sorted(existing + new, key=lambda e: e["date"])[-MAXN:]
os.makedirs(os.path.dirname(OUT), exist_ok=True)
json.dump(allv, open(OUT, "w"))
os.chmod(OUT, 0o600)
print(f"added {len(new)}; voice.json now has {len(allv)} entries")
