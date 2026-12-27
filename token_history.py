"""Read Codex token counters. The caller supplies and retains the incremental index in memory."""
import contextlib
import datetime as dt
import hashlib
import functools
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
from stat import S_ISREG
import subprocess
import sys
import time
import uuid

try:
    from compression.zstd import ZstdError, ZstdFile
except ImportError:
    ZstdFile = None
    ZstdError = OSError

FILE_ID = re.compile(r"([0-9a-fA-F-]{36})\.jsonl(?:\.zst)?$")
# Skip only known, top-level shapes. A nested "type" can precede the
# actual envelope, especially in re-serialized or extended usage records.
_HEADER = (rb'^\s*\{\s*(?:"timestamp"\s*:\s*"[0-9T+Z.: -]{1,48}"\s*,\s*)?'
           rb'(?:"ordinal"\s*:\s*[0-9]{1,19}\s*,\s*)?"type"\s*:\s*"')
SKIP_BODY = re.compile(_HEADER + rb'(?:response_item|world_state|compacted)"\s*,')
EVENT_TYPE = re.compile(_HEADER + rb'event_msg"\s*,\s*"payload"\s*:\s*\{\s*"type"\s*:\s*"([a-z0-9_]+)"')

VERSION_NAME = re.compile(
    r"rollout-[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}-"
    r"([0-9a-fA-F-]{36})(?:_([0-9a-fA-F-]{36}))?\.jsonl(?:\.zst)?$"
)
# Fast path limited to the canonical, flat Rust header. A quoted type in
# nested content cannot mark an unknown or reordered envelope as skippable.
NON_COUNTER = re.compile(
    rb'^\s*\{\s*"timestamp"\s*:\s*"[0-9T+Z.: -]{1,48}"\s*,\s*'
    rb'"ordinal"\s*:\s*(0|[1-9][0-9]{0,18})\s*,\s*'
    rb'"type"\s*:\s*"(?:response_item|world_state|compacted)"\s*,'
)
MAX_LINE = 256 * 1024
MAX_EVENT = 4 * 1024 * 1024
INDEX_VERSION = 4
BAD_UNICODE = re.compile(r"[\ud800-\udfff]")
MAX_DATE = 253_402_300_800
ROW_PROBLEM = "部分用量记录不完整"
FOLDER_PROBLEM = "部分历史目录无法读取"
INDEX_PROBLEM = "部分对话索引无法读取"
CHAIN_PROBLEM = "部分对话历史不完整"
UNKNOWN_VERSION = "未计入版本不明的对话"
MAX_INTEGER = (1 << 63) - 1


def counter(value):
    return type(value) is int and 0 <= value <= MAX_INTEGER


def identifier(value):
    if isinstance(value, str) and 0 < len(value) <= 256:
        if BAD_UNICODE.search(value):
            raise ValueError("invalid identifier")
        return value
    return ""


def timestamp(text):
    stamp = dt.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()
    if not 0 <= stamp < MAX_DATE:
        raise ValueError("unsupported timestamp")
    return stamp


def hour_start(stamp):
    local = dt.datetime.fromtimestamp(stamp, dt.timezone.utc).astimezone()
    return str(int(local.replace(minute=0, second=0, microsecond=0).timestamp()))


def uuid_time(identifier):
    try:
        value = uuid.UUID(identifier)
        stamp = (value.int >> 80) / 1000 if value.version == 7 else 0
        return stamp if stamp < MAX_DATE else 0
    except (TypeError, AttributeError, ValueError):
        return 0


@contextlib.contextmanager
def open_log(path):
    if path.suffix != ".zst":
        with path.open("rb", buffering=512 * 1024) as stream:
            yield stream
    elif ZstdFile is not None:
        with ZstdFile(path, "rb") as stream:
            yield stream
    else:
        binary = next((p for p in ("/opt/homebrew/bin/zstd", "/usr/local/bin/zstd",
                                   shutil.which("zstd")) if p and os.access(p, os.X_OK)), None)
        if not binary:
            raise FileNotFoundError("zstd")
        with subprocess.Popen([binary, "-qdc", "--", str(path)], stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL) as child:
            try:
                yield child.stdout
            finally:
                child.stdout.close()
            if child.wait():
                raise OSError("zstd stream")


def catalogue_stamps(home):
    """Capture title and owner sources before reading them, including SQLite WAL writes."""
    try:
        paths = [p for p in home.iterdir()
                 if p.name == "session_index.jsonl" or (p.name.startswith("state_") and
                 p.name.endswith((".sqlite", ".sqlite-wal", ".sqlite-journal")))]
        result = {}
        for path in paths:
            if BAD_UNICODE.search(path.name):
                return None
            info = path.stat()
            if not S_ISREG(info.st_mode):
                return None
            result[path.name] = [info.st_size, info.st_mtime_ns, info.st_ctime_ns]
        return result
    except OSError:
        return None


def thread_metadata(home, failures):
    names, paths, accounts = {}, {}, {}
    # Prefer the newest complete catalogue. Do not mix rows from a broken
    # query or use a stale database as evidence of a thread's current version.
    def version(path):
        suffix = path.stem[6:]
        return int(suffix) if suffix.isascii() and suffix.isdigit() else -1

    databases = sorted(home.glob("state_*.sqlite"), key=version, reverse=True)
    for db in databases:
        if version(db) < 0:
            continue
        try:
            if not S_ISREG(db.stat().st_mode):
                raise OSError("not a database")
            with contextlib.closing(sqlite3.connect(db.as_uri() + "?mode=ro", uri=True, timeout=0.4)) as conn:
                cols = {row[1] for row in conn.execute("pragma table_info(threads)")}
                label = "name" if "name" in cols else "null"
                title = "title" if "title" in cols else "null"
                owner = "creator_account_id" if "creator_account_id" in cols else "null"
                query = f"select id,{label},{title},rollout_path,{owner} from threads"
                explicit = set()
                for raw_id, name, title, path, account in conn.execute(query):
                    ident = identifier(raw_id)
                    if not ident:
                        continue
                    if isinstance(name, str) and name.strip():
                        explicit.add(ident)
                        title = name
                    if isinstance(title, str) and title:
                        names[ident] = " ".join(title.split())[:140]
                    if isinstance(path, str) and path:
                        paths[ident] = os.path.normpath(path).removesuffix(".zst")
                    if isinstance(account, str) and account:
                        accounts[ident] = hashlib.sha256(account.encode()).hexdigest()[:12]
            break
        except (OSError, sqlite3.Error, ValueError):
            names, paths, accounts = {}, {}, {}
            failures.add(INDEX_PROBLEM)
            # A prior schema may still provide useful labels, never a pointer.
    else:
        explicit = set()
    if INDEX_PROBLEM in failures:
        paths.clear()
        accounts.clear()

    # Manual renames in the append-only index take precedence over generated
    # titles. An explicit database name remains authoritative.
    try:
        index = home / "session_index.jsonl"
        if not S_ISREG(index.stat().st_mode):
            raise OSError("not a regular file")
        with index.open("rb") as stream:
            for line in iter(lambda: stream.readline(MAX_LINE), b""):
                if len(line) == MAX_LINE and not line.endswith(b"\n"):
                    while line and not line.endswith(b"\n"):
                        line = stream.readline(MAX_LINE)
                    continue
                try:
                    row = json.loads(line)
                    key = identifier(row.get("id"))
                    name = row.get("thread_name")
                    if key and key not in explicit and isinstance(name, str) and name.strip():
                        names[key] = BAD_UNICODE.sub("\ufffd", " ".join(name.split())[:140])
                except (ValueError, KeyError, TypeError, AttributeError, RecursionError):
                    continue
    except FileNotFoundError:
        pass
    except OSError:
        failures.add(INDEX_PROBLEM)
    return names, paths, accounts


def fingerprint(stream, offset):
    # Appends are common. Verify three bounded regions including the committed
    # boundary, even if a large unrelated line separates edits from that boundary.
    digest = hashlib.blake2s(digest_size=16)
    for start in sorted({0, max(0, offset // 2 - 2048), max(0, offset - 4096)}):
        stream.seek(start)
        digest.update(stream.read(min(4096, offset - start)))
    return digest.hexdigest()


@functools.lru_cache(maxsize=4096)
def minute_hour(minute):
    return hour_start(minute)


def input_counts(usage, amount):
    """Cached input is a subset of input. Never infer a missing count as zero."""
    if not counter(amount) or not counter(usage.get("total_tokens")) or usage["total_tokens"] != amount:
        return None  # Only part of this snapshot was credited.
    inputs, cached = usage.get("input_tokens"), usage.get("cached_input_tokens")
    if not counter(inputs) or not counter(cached) or not cached <= inputs <= amount:
        return None
    if "output_tokens" in usage:
        output = usage["output_tokens"]
        if not counter(output) or inputs + output != amount:
            return None
    return {"input": inputs, "cached": cached}


def add_counts(previous, counts):
    if previous is None or counts is None:
        return None
    return {key: previous[key] + counts[key] for key in ("input", "cached")}


def credit(record, stamp, amount, usage):
    if not counter(amount) or not amount or amount > MAX_INTEGER - record["total"]:
        return
    minute = int(stamp // 60) * 60
    hour = minute_hour(minute)
    record["hours"][hour] = record["hours"].get(hour, 0) + amount
    key = str(minute)
    record["minutes"][key] = record["minutes"].get(key, 0) + amount
    # Use the same accepted response as the minute buckets. Replacing the
    # dictionaries keeps cached snapshots immutable across append scans.
    counts = input_counts(usage, amount)
    state = record["inputCache"]
    record["inputCache"] = dict(total=add_counts(state["total"], counts),
                                 turn=add_counts(state["turn"], counts), latest=counts)
    record["total"] += amount
    record["turnTokens"] += amount
    record["latest"] = amount
    record["latestAt"] = int(stamp)


def set_turn(record, turn, stamp):
    if turn and record["turn"] != turn:
        record["turn"], record["turnTokens"] = turn, 0
        record["turnAt"] = int(uuid_time(turn) or stamp)
        record["inputCache"] = dict(record["inputCache"], turn=dict(input=0, cached=0))


def component_step(record, event, direct, usage):
    """Check independent cumulative counters against this request's entire breakdown."""
    payload = event["payload"]
    cumulative = (payload.get("thread_token_usage") if direct else
                  (payload.get("info") or {}).get("total_token_usage")) or {}
    fields = ("input_tokens", "cached_input_tokens", "output_tokens", "total_tokens")
    key = "directComponents" if direct else "snapshotComponents"
    previous = record.get(key)
    current = [cumulative.get(k) for k in fields]
    if not all(counter(x) for x in current):
        record[key] = None
        return False
    record[key] = current
    if not isinstance(previous, list) or len(previous) != len(fields) or not all(counter(x) for x in previous):
        return False
    return (input_counts(usage, usage.get("total_tokens")) is not None
            and all(counter(usage.get(k)) and new-old == usage[k]
                    for k, old, new in zip(fields, previous, current)))


def usage_marker(record, event, stamp, direct, total, usage):
    """Only one adjacent observation can be the other view of this response."""
    fields = ("input_tokens", "cached_input_tokens", "cache_write_input_tokens",
              "output_tokens", "reasoning_output_tokens", "total_tokens")
    values = [usage.get(name, 0) for name in fields]
    step = component_step(record, event, direct, usage)
    if (not all(counter(n) for n in values) or not values[-1]
            or not counter(total) or total < values[-1]):
        return None
    payload = event["payload"]
    turn = identifier(payload.get("turn_id")) or record["turn"]
    ordinal = event.get("ordinal")
    ref = identifier(payload.get("response_id"))
    return dict(direct=direct, stamp=stamp, total=total, turn=turn, componentStep=step,
                response=hashlib.blake2s(ref.encode(), digest_size=12).hexdigest() if ref else "",
                ordinal=ordinal if counter(ordinal) else None,
                parts=values, detailed="input_tokens" in usage and "output_tokens" in usage)


def matches_marker(previous, current):
    if not previous or not current or previous["direct"] == current["direct"]:
        return False
    if previous["turn"] and current["turn"] and previous["turn"] != current["turn"]:
        return False
    if previous["response"] and current["response"]:
        return previous["response"] == current["response"]
    if previous["total"] == current["total"]:
        return previous["parts"][-1] == current["parts"][-1]
    if (not current["turn"] or previous["turn"] != current["turn"]
            or not previous["detailed"] or not current["detailed"]
            or previous["parts"] != current["parts"]):
        return False
    before, after = previous["ordinal"], current["ordinal"]
    # A repeated snapshot can leave its cumulative series behind the direct
    # series. Allow an intervening tool event only if both series independently
    # advanced by the same input, cached input, output and total. Require the
    # same turn, matching full request vectors and ordered, adjacent usage.
    if (previous.get("componentStep") and current.get("componentStep")
            and before is not None and after is not None and before < after
            and previous["stamp"] <= current["stamp"]):
        return True
    # For older formats without a comparable baseline keep the strict rule.
    return (abs(previous["stamp"] - current["stamp"]) <= 0.010
            and ((before is None and after is None) or
                 (before is not None and after == before + 1)))


def update_event(record, event, stamp, inherited=False):
    payload = event["payload"]
    owner = payload.get("thread_id")
    direct = event["type"] == "token_usage_record"
    info = payload if direct else payload.get("info") or {}
    total = (info.get("thread_token_usage" if direct else "total_token_usage") or {}).get("total_tokens")
    if owner and owner != record["id"]:
        if record["fork"] and owner == record["parent"] and counter(total) and not record["total"]:
            record["prev"] = total
        return
    if inherited or record["inherited"] or (
            record["start"] is None and record["fork"] and stamp < record["born"]):
        if counter(total):
            record["prev"] = total
        return
    previous = record["prev"]
    if direct:
        # Only own-thread records are authoritative. A fork can copy the parent's
        # response verbatim, even with a new timestamp.
        amount = (payload.get("usage") or {}).get("total_tokens")
        response = identifier(payload.get("response_id"))
        if owner != record["id"] or not response or not counter(amount) or not amount:
            return
        key = hashlib.blake2s(response.encode(), digest_size=12).hexdigest()
        if key in record["responses"]:
            return
        marker = usage_marker(record, event, stamp, True, total, payload["usage"])
        record["responses"][key] = 1
        if matches_marker(record["marker"], marker):
            record["marker"] = None
            return
        record["marker"] = marker
        if counter(total) and total >= amount:
            record["prev"] = total
            record["pending"] = 0
        else:
            record["pending"] += amount
        set_turn(record, identifier(payload.get("turn_id")), stamp)
        credit(record, stamp, amount, payload["usage"])
        return

    # A rate-limit refresh can repeat the previous token counters.
    rates = payload.get("rate_limits")
    if isinstance(rates, dict) and rates.get("limit_id") in (None, "codex"):
        for window in (rates.get("primary"), rates.get("secondary")):
            if not isinstance(window, dict) or window.get("window_minutes") != 10080:
                continue
            end, used = window.get("resets_at"), window.get("used_percent")
            if (type(end) in (int, float) and type(used) in (int, float) and
                    0 <= used <= 100 and stamp < end <= stamp + 7 * 86400 + 300):
                key = str(int(end))
                if stamp >= record["weeks"].get(key, [0])[0]:
                    record["weeks"][key] = [int(stamp), used]

    if not counter(total):
        return
    usage = info.get("last_token_usage") or {}
    last = usage.get("total_tokens")
    marker = usage_marker(record, event, stamp, False, total, usage)
    if matches_marker(record["marker"], marker):
        record.update(marker=None, lastSnapshot=total, prev=total, pending=0)
        return
    if record["lastSnapshot"] == total:
        return
    record["lastSnapshot"] = total
    if previous == total:
        return
    record["marker"] = None
    record["prev"] = total
    pending, record["pending"] = record["pending"], 0
    if pending:
        # A response without a thread cumulative value can be followed by its
        # aggregate snapshot. Only a positive, unmatched suffix is new.
        if previous is None or total < previous:
            return
        amount = total - previous - pending
        if counter(last):
            amount = min(amount, last)
    elif counter(last):
        amount = last
    elif previous is not None and total >= previous:
        amount = total - previous
    else:
        return
    if counter(amount) and amount:
        record["marker"] = marker
        set_turn(record, identifier(payload.get("turn_id")), stamp)
    credit(record, stamp, amount, usage)


def consume(record, line):
    head = line[:512]
    if SKIP_BODY.match(head):
        return
    event = EVENT_TYPE.match(head)
    if event and event[1] not in (b"token_count", b"task_started"):
        return
    consume_event(record, json.loads(line))


def consume_event(record, event):
    kind, payload = event["type"], event["payload"]
    if not isinstance(payload, dict):
        return
    if kind == "session_meta":
        if record["meta"]:
            return
        ident = identifier(payload.get("id")) or record["id"]
        born = uuid_time(ident) or timestamp(payload.get("timestamp") or event["timestamp"])
        base = payload.get("history_base")
        session = identifier(payload.get("session_id"))
        ordinal = event.get("ordinal")
        record["firstOrdinal"] = ordinal if counter(ordinal) else None
        record["paginated"] = payload.get("history_mode") == "paginated"
        pointer = None
        ref = identifier(base.get("thread_id")) if isinstance(base, dict) else ""
        if base is not None:
            pointer = []  # Present but unusable is distinct from a root segment.
            if ref and counter(base.get("end_byte_offset")) and counter(base.get("end_ordinal_exclusive")):
                pointer = [ref, base["end_byte_offset"], base["end_ordinal_exclusive"]]
        record["base"] = pointer
        parent = (identifier(payload.get("forked_from_id")) or identifier(payload.get("parent_thread_id"))
                  or (session if session != ident else "") or ("" if record.get("versioned") else ref))
        start = payload.get("subagent_history_start_ordinal")
        account = payload.get("creator_account_id")
        record.update(meta=True, id=ident, born=born, parent=parent, fork=bool(parent or counter(start)),
                      start=start if counter(start) else None,
                      ownAccount=hashlib.sha256(account.encode()).hexdigest()[:12]
                      if isinstance(account, str) and account else "")
        return
    ordinal = event.get("ordinal")
    turn_event = kind == "turn_context" or (kind == "event_msg" and payload.get("type") == "task_started")
    measurement = kind == "token_usage_record" or (kind == "event_msg" and payload.get("type") == "token_count")
    if not turn_event and not measurement:
        return
    if counter(ordinal) and ordinal <= record["ordinal"]:
        return
    # A malformed measurement must not advance the ordinal, turn, or
    # cumulative count. Swift uses the same date range for local buckets.
    stamp = timestamp(event["timestamp"])
    inherited = False
    if counter(ordinal):
        if record["start"] is not None:
            inherited = ordinal < record["start"]
            record["inherited"] = inherited
    elif record["start"] is not None and record["ordinal"] < record["start"]:
        inherited = True
    if turn_event:
        turn = identifier(payload.get("turn_id"))
        if turn:
            turn_time = uuid_time(turn)
            if not turn_time:
                # Legacy turn IDs carry no creation time. Compare them only along
                # an explicit parent edge, never across independent conversations.
                record["legacyTurns"][turn] = 1
            record["inherited"] = inherited or (
                record["start"] is None and record["fork"] and
                ((turn_time or stamp) < record["born"] or turn in record["copiedTurns"]))
            if not record["inherited"]:
                set_turn(record, turn, stamp)
    else:
        update_event(record, event, stamp, inherited)
    if counter(ordinal):
        record["ordinal"] = ordinal


def empty_record(ident, copied=()):
    return dict(id=ident, meta=False, account="", ownAccount="", parent="", born=uuid_time(ident), fork=False,
               inherited=False, turn="", turnTokens=0, turnAt=0, prev=None, latest=0, ordinal=-1,
               inputCache=dict(total=dict(input=0, cached=0), turn=dict(input=0, cached=0), latest=None),
               latestAt=0, total=0, hours={}, minutes={}, weeks={}, offset=0, start=None,
               pending=0, responses={}, legacyTurns={}, copiedTurns=sorted(copied), skipping=False, oversized=False,
               directComponents=None, snapshotComponents=None,
               malformed=False, base=None, paginated=False, firstOrdinal=None, marker=None, lastSnapshot=None)


def broken_row(record):
    record["malformed"] = True
    record["inputCache"] = dict(total=None, turn=None, latest=None)
    # A subsequent cumulative-only snapshot cannot locate the missing change.
    record.update(prev=None, pending=0, marker=None, lastSnapshot=None,
                  directComponents=None, snapshotComponents=None)


def read_file(path, ident, cached, stat, copied=(), seed=None):
    compressed = path.suffix == ".zst"
    rec = empty_record(ident, copied)
    match = VERSION_NAME.fullmatch(path.name)
    rec["versioned"] = bool(match and match[2])
    with open_log(path) as stream:
        if not compressed:
            if (cached and (cached["dev"], cached["inode"]) == (stat.st_dev, stat.st_ino)
                    and stat.st_size > cached["size"] and cached["offset"] > 0
                    and fingerprint(stream, cached["offset"]) == cached["anchor"]):
                rec = cached.copy()
                for key in ("minutes", "hours", "weeks", "responses", "legacyTurns"):
                    rec[key] = rec[key].copy()
            stream.seek(rec["offset"])
        if seed is not None and rec["offset"] == 0:
            rec = seed()
            rec.update(skipping=False, offset=0, meta=False, versioned=True)
        remaining = None if compressed else stat.st_size - rec["offset"]
        consumed = rec["offset"]
        parts = bytearray()
        while remaining is None or remaining > 0:
            limit = MAX_LINE if compressed else min(MAX_LINE, remaining)
            line = stream.readline(limit)
            if not line:
                if not compressed:
                    raise OSError("rollout shortened")
                if parts:
                    line, parts = bytes(parts), bytearray()
                else:
                    break
            else:
                consumed += len(line)
                if not compressed:
                    remaining -= len(line)
                complete = line.endswith(b"\n")
                if rec["skipping"]:
                    rec["offset"], rec["skipping"] = consumed, not complete
                    continue
                if not complete:
                    if not parts and len(line) == MAX_LINE and SKIP_BODY.match(line[:512]):
                        rec["offset"], rec["skipping"] = consumed, True
                        continue
                    if len(parts) + len(line) > MAX_EVENT:
                        rec["offset"], rec["skipping"], rec["oversized"] = consumed, True, True
                        parts.clear()
                        broken_row(rec)
                        continue
                    parts.extend(line)
                    continue
                rec["offset"] = consumed
                if parts:
                    if len(parts) + len(line) > MAX_EVENT:
                        rec["oversized"] = True
                        broken_row(rec)
                        parts.clear()
                        continue
                    parts.extend(line)
                    line = bytes(parts)
                    parts.clear()
            try:
                consume(rec, line)
            except (KeyError, TypeError, ValueError, OverflowError, AttributeError, RecursionError, OSError):
                if line.strip():
                    broken_row(rec)
                continue
        if not compressed:
            rec["anchor"] = fingerprint(stream, rec["offset"])
    rec.update(dev=stat.st_dev, inode=stat.st_ino, size=stat.st_size, mtime=stat.st_mtime_ns, ctime=stat.st_ctime_ns)
    return rec


def reusable(entry):
    if not isinstance(entry, dict) or not all(k in entry for k in (
            "dev", "inode", "mtime", "ctime", "size", "offset", "parent", "ownAccount", "account",
            "prev", "turn", "turnAt", "turnTokens", "ordinal", "start", "pending", "fork", "meta",
            "inherited", "born", "latest", "latestAt", "total", "oversized", "skipping", "copiedTurns",
            "malformed", "base", "paginated", "firstOrdinal", "marker", "lastSnapshot")):
        return False
    counts = entry.get("inputCache")
    if not isinstance(counts, dict) or set(counts) != {"total", "turn", "latest"}:
        return False
    for key, bound in (("total", "total"), ("turn", "turnTokens"), ("latest", "latest")):
        item = counts[key]
        if item is not None and not (isinstance(item, dict) and counter(item.get("cached"))
                                     and counter(item.get("input")) and counter(entry.get(bound))
                                     and item["cached"] <= item["input"] <= entry[bound]):
            return False
    return (identifier(entry.get("id")) and counter(entry["offset"]) and counter(entry["size"])
            and counter(entry["total"]) and counter(entry["pending"]) and isinstance(entry["copiedTurns"], list)
            and all(isinstance(entry.get(k), dict) for k in ("minutes", "hours", "weeks", "responses", "legacyTurns")))


def discover_logs(root, leaves, failures):
    """Modern rollouts shadow a compressed sibling only in the same folder."""
    names = set(leaves)
    stems = dict.fromkeys(n.removesuffix(".zst") for n in leaves if n.startswith("rollout-") and FILE_ID.search(n))
    for stem in stems:
        if BAD_UNICODE.search(stem):
            failures.add(ROW_PROBLEM)
            continue
        plain = Path(root, stem)
        twin = stem + ".zst" in names
        # A restore can publish the plain file after the directory was listed.
        # Conversely, a freshly archived plain path may already have disappeared.
        try:
            try:
                path = plain
                info = path.stat()
            except FileNotFoundError:
                path = Path(root, stem + ".zst")
                info = path.stat()
            if not S_ISREG(info.st_mode):
                raise OSError("not a regular file")
            yield path, info, FILE_ID.search(stem)[1], twin and path == plain
        except FileNotFoundError:
            continue
        except OSError:
            failures.add("部分本机记录暂时无法读取。")



def signature(entry):
    return [entry[name] for name in ("dev", "inode", "size", "mtime", "ctime")]


def require_unchanged(path, entry):
    info = path.stat()
    if (not S_ISREG(info.st_mode) or
        [info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns] != signature(entry)):
        raise OSError("segment changed")
    return info


def retained_chain(head, segments, files):
    """Follow only explicit edges inside the same stable thread."""
    current = head
    seen, links, accounts = {head}, [], set()
    while True:
        part = files[current]
        if part["account"]:
            accounts.add(part["account"])
        start = part["firstOrdinal"]
        if (not part["meta"] or not part["paginated"] or not counter(start)
                or part["parent"] or part["start"] is not None or len(accounts) > 1):
            raise ValueError("different owner or inherited history")
        if part["base"] is None:
            if start != 0:
                raise ValueError("missing initial reference")
            break
        source, offset, end = part["base"]
        keys = segments.get(source, [])
        if (len(keys) != 1 or keys[0] in seen or len(links) >= 64 or
                not counter(offset) or not offset or not counter(end) or not end or start != end):
            raise ValueError("ambiguous or malformed reference")
        current = keys[0]
        if files[current]["firstOrdinal"] is None or files[current]["firstOrdinal"] >= end:
            raise ValueError("empty or backward segment")
        seen.add(current)
        links.append([current, offset, end, signature(files[current])])
    return list(reversed(links)), next(iter(accounts), "")


def read_prefixes(home, ident, links, files):
    """Read exclusive JSONL prefixes in chronological order, in decoded bytes."""
    rec = empty_record(ident)
    ordinal = 0
    for key, limit, end, _ in links:
        path, entry = home / key, files[key]
        require_unchanged(path, entry)
        if ordinal != entry["firstOrdinal"]:
            raise ValueError("discontinuous history")
        remaining = limit
        with open_log(path) as stream:
            while remaining:
                if ordinal >= end:
                    raise ValueError("extra record in prefix")
                line = stream.readline(min(MAX_LINE, remaining))
                remaining -= len(line)
                if not line:
                    raise ValueError("short prefix")
                skip = NON_COUNTER.match(line[:512]) if ordinal != entry["firstOrdinal"] else None
                if skip:
                    if int(skip[1]) != ordinal:
                        raise ValueError("unexpected non-counter ordinal")
                    while not line.endswith(b"\n"):
                        line = stream.readline(min(MAX_LINE, remaining))
                        if not line:
                            raise ValueError("incomplete non-counter")
                        remaining -= len(line)
                    ordinal += 1
                    continue
                if not line.endswith(b"\n"):
                    rest = stream.readline(min(MAX_EVENT + 1 - len(line), remaining))
                    remaining -= len(rest)
                    line += rest
                if not line.endswith(b"\n") or len(line) > MAX_EVENT:
                    raise ValueError("incomplete prefix")
                event = json.loads(line)
                n = event.get("ordinal")
                if not counter(n) or n != ordinal:
                    raise ValueError("unexpected ordinal")
                if ordinal == entry["firstOrdinal"]:
                    if event["type"] != "session_meta" or event["payload"]["id"] != ident:
                        raise ValueError("different thread")
                elif event["type"] == "session_meta":
                    raise ValueError("extra header")
                consume_event(rec, event)
                ordinal += 1
            # The command-line decoder checks its exit status on close.
            if path.suffix == ".zst" and ZstdFile is None:
                while stream.read(MAX_LINE):
                    pass
        if ordinal != end:
            raise ValueError("prefix cutoff mismatch")
        require_unchanged(path, entry)
    return rec


def resolve_versions(home, chosen, files, catalogue, previous, failures):
    """The selected record is logical. Keep its physical tail for future scans."""
    physical = {}
    versions = {}
    for key, entry in files.items():
        if not entry.get("versioned") and not entry["paginated"]:
            continue
        match = VERSION_NAME.fullmatch(Path(key).name)
        if match and match[1] == entry["id"]:
            versions.setdefault(entry["id"], {}).setdefault(match[2] or match[1], []).append(key)
    for ident, segments in versions.items():
        if ident not in chosen:
            continue
        head = chosen[ident]
        expected = catalogue.get(ident)
        if len(segments) == 1 and ident in segments:
            # If a newer paginated version has disappeared, the original
            # file can still be present but is no longer the current one.
            known = VERSION_NAME.fullmatch(Path(expected).name) if expected else None
            if not known or not known[2]:
                continue
        # Directory order, size and timestamps do not establish which branch
        # is current. In particular the largest file may be an abandoned tail.
        if len(segments) > 1 or expected:
            if expected != str(home / head).removesuffix(".zst"):
                failures.add(UNKNOWN_VERSION)
                chosen.pop(ident)
                continue
        entry = files[head]
        if not entry.get("versioned"):
            continue
        try:
            chain, account = retained_chain(head, segments, files)
            if not chain:
                continue
            prior = previous.get(head)
            if not reusable(prior) or prior.get("lineage") != chain:
                prior = None
            if prior and signature(prior) == signature(entry):
                resolved = prior.copy()
            else:
                path = home / head
                info = require_unchanged(path, entry)
                resolved = read_file(path, ident, prior, info,
                                     seed=lambda: read_prefixes(home, ident, chain, files))
                require_unchanged(path, entry)
                if resolved["id"] != ident or resolved["base"] != entry["base"] or not resolved["meta"]:
                    raise ValueError("head changed")
            resolved.update(lineage=chain, account=account)
            physical[head] = entry
            files[head] = resolved
        except (ValueError, TypeError, KeyError, AttributeError, RecursionError,
                OverflowError, EOFError, OSError, ZstdError):
            # A valid local tail remains useful when its parent is absent.
            failures.add(CHAIN_PROBLEM)
    return physical


def scan(home, old):
    stamps = catalogue_stamps(home)
    failures = set()
    names, catalogue, accounts = thread_metadata(home, failures)
    # Opening a read-only WAL database may create an empty sidecar. Record
    # only that harmless appearance, not concurrent commits or replacements.
    if stamps is not None:
        for db in list(stamps):
            log = db + "-wal"
            if not db.endswith(".sqlite") or log in stamps:
                continue
            try:
                info = (home / log).stat()
                if info.st_size == 0 and S_ISREG(info.st_mode):
                    stamps[log] = [0, info.st_mtime_ns, info.st_ctime_ns]
            except OSError:
                pass
    files, chosen, ranks, directories = {}, {}, {}, {}
    zone = [os.environ.get("TZ", ""), os.path.realpath("/etc/localtime"), time.timezone, *time.tzname]
    minute_hour.cache_clear()
    prior = {}
    previous = {}
    if (isinstance(old, dict) and old.get("version") == INDEX_VERSION and old.get("zone") == zone
            and old.get("home") == str(home) and isinstance(old.get("files"), dict)):
        previous = old["files"]
        prior = previous.copy()
        if isinstance(old.get("segments"), dict):
            prior.update(old["segments"])
    read = 0
    for directory in ("sessions", "archived_sessions"):
        directories[directory] = -1
        def unavailable(error):
            if isinstance(error, FileNotFoundError) and error.filename == str(home / directory):
                return  # Either optional top-level folder may be absent.
            failures.add(FOLDER_PROBLEM)

        for root, _, leaves in os.walk(home / directory, onerror=unavailable):
            if BAD_UNICODE.search(root):
                failures.add(FOLDER_PROBLEM)
                continue
            try:
                directories[str(Path(root).relative_to(home))] = os.stat(root).st_mtime_ns
            except OSError:
                failures.add(FOLDER_PROBLEM)
                continue
            for path, stat, filename_id, shadowed in discover_logs(root, leaves, failures):
                key = str(path.relative_to(home))
                try:
                    cached = prior.get(key)
                    if not reusable(cached) or (path.suffix != ".zst" and not cached.get("anchor")):
                        cached = None
                    if (cached and (cached["dev"], cached["inode"], cached["size"], cached["mtime"], cached["ctime"])
                            == (stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns)):
                        entry = cached.copy()
                    else:
                        entry = read_file(path, filename_id, cached, stat)
                        read += 1
                    if shadowed and not entry["meta"] and not entry["total"]:
                        failures.add("部分明文记录为空或尚未写完。")
                    if entry.get("versioned"):
                        name = VERSION_NAME.fullmatch(path.name)
                        if not entry["meta"] or name[1] != entry["id"]:
                            failures.add(CHAIN_PROBLEM)
                            continue
                    files[key] = entry
                    ident = entry["id"]
                    entry["account"] = entry["ownAccount"] or accounts.get(ident, "")
                    if entry["oversized"]:
                        failures.add("部分用量记录超过 4 MiB，已跳过。")
                    elif entry["malformed"]:
                        failures.add(ROW_PROBLEM)
                    rank = (catalogue.get(ident) == str(path).removesuffix(".zst"), ident.lower() == filename_id.lower(),
                            entry["latestAt"], entry["total"], directory == "sessions", path.suffix != ".zst", key)
                    if ident not in ranks or rank > ranks[ident]:
                        ranks[ident], chosen[ident] = rank, key
                except FileNotFoundError as err:
                    if str(err) == "zstd":
                        failures.add("部分压缩记录需要 zstd 或 Python 3.14 才能读取。")
                except (OSError, EOFError, ValueError, ZstdError):
                    failures.add("部分本机记录暂时无法读取。")
    segments = resolve_versions(home, chosen, files, catalogue, previous, failures)
    # The parent may be discovered later, moved, or appended to independently.
    # Only reread a legacy child if the intersection of shared turn IDs changes.
    for path in list(chosen.values()):
        entry = files[path]
        if entry["parent"] and entry["legacyTurns"] and entry["start"] is None:
            ancestor = files.get(chosen.get(entry["parent"]), {})
            copied = entry["legacyTurns"].keys() & ancestor.get("legacyTurns", {}).keys()
            if copied != set(entry["copiedTurns"]):
                try:
                    source = home / path
                    child = read_file(source, entry["id"], None, source.stat(), copied)
                    if child["id"] != entry["id"] or child["parent"] != entry["parent"]:
                        raise OSError("rollout replaced")
                except (OSError, EOFError, ValueError, ZstdError):
                    failures.add("部分子会话暂时无法读取。")
                    chosen.pop(entry["id"])
                    continue
                child["account"] = child["ownAccount"] or accounts.get(child["id"], "")
                files[path] = entry = child
                read += 1
        # Subagents may omit the account field but explicitly identify a parent.
        parent = entry["parent"]
        seen = {entry["id"]}
        while not entry["account"] and parent and parent not in seen:
            seen.add(parent)
            ancestor = files.get(chosen.get(parent), {})
            entry["account"] = accounts.get(parent) or ancestor.get("account", "")
            parent = ancestor.get("parent")
    return dict(version=INDEX_VERSION, files=files, segments=segments, chosen=chosen, directories=directories,
                names={i: names[i] for i in chosen if i in names}, issues=sorted(failures),
                retry=bool(failures & {INDEX_PROBLEM, FOLDER_PROBLEM, "部分本机记录暂时无法读取。",
                                        "部分子会话暂时无法读取。"}),
                zone=zone, home=str(home), catalogue=stamps, read=read)


if __name__ == "__main__":
    try:
        os.nice(8)
    except OSError:
        pass
    home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex").expanduser().absolute()
    try:
        previous = json.load(sys.stdin)
    except (ValueError, RecursionError):
        previous = {}
    result = scan(home, previous)
    json.dump(result, sys.stdout, ensure_ascii=False, separators=(",", ":"))
