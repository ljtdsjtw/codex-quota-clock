"""Time only the local indexer on synthetic reverted histories."""
import argparse
import datetime as dt
import json
from pathlib import Path
import sqlite3
import statistics
import tempfile
import time
import uuid

from test_history_integrity import meta, path, request
from test_token_history import BASE, CHAT, history


def fixture(home, depth, size):
    database = sqlite3.connect(home / "state_5.sqlite")
    database.execute("create table threads(id text primary key, title text, rollout_path text)")
    prefix, parent = b"", None
    for idx in range(depth):
        ordinal = idx * 3
        ident = CHAT if idx == 0 else str(uuid.UUID(int=uuid.UUID(CHAT).int + idx))
        current = path(home, ident)
        stamp = dt.datetime.fromtimestamp(BASE+idx*60, dt.timezone.utc).isoformat()
        saved = json.dumps(dict(timestamp=stamp, ordinal=ordinal+1, type="response_item",
                                payload=dict(type="message", content="x"*size)),
                           separators=(",",":")).encode() + b"\n"
        prefix = (meta(ordinal,parent,len(prefix)) + saved +
                  request(BASE+idx*60,ordinal+2,7,7*(idx+1),ref="sample-"+str(idx)))
        abandoned = request(BASE+idx*60+1,ordinal+3,90,7*(idx+1)+90,ref="removed-"+str(idx))
        current.write_bytes(prefix + (abandoned if idx + 1 < depth else b""))
        parent = ident
    database.execute("insert into threads values(?, 'demo', ?)", (CHAT,str(current)))
    database.commit()
    database.close()
    return current


def verify(root, depth, size):
    head = fixture(root,depth,size)
    volume = sum(p.stat().st_size for p in root.rglob("*.jsonl"))
    def measure(index, expected):
        before = time.perf_counter()
        new = history.scan(root,index)
        elapsed = (time.perf_counter()-before)*1000
        selected = new["files"][new["chosen"][CHAT]]
        if new["issues"] or selected["total"] != expected:
            raise AssertionError((new["issues"],selected["total"],expected))
        return new, elapsed

    cold, warm, incremental = [],[],[]
    amount = 7*depth
    for i in range(5):
        latest, t = measure({},amount)
        cold.append(t)
        for _ in range(2):
            latest, t = measure(latest,amount)
            warm.append(t)
        amount += 3
        with head.open("ab") as stream:
            stream.write(request(BASE+depth*60+i,depth*3+i,3,amount,ref="new-"+str(i)))
        latest, t = measure(latest,amount)
        incremental.append(t)
    clean, _ = measure({},amount)
    assert latest["files"] == clean["files"]
    print("segments",depth,"source bytes",volume,"retained",amount,"index bytes",
          len(json.dumps(clean,separators=(",",":"))),"median ms",
          *(f"{label}={statistics.median(samples):.2f}" for label,samples in
            [("cold",cold),("warm",warm),("append",incremental)]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--depth",type=int,default=24)
    parser.add_argument("--size",type=int,default=512*1024)
    args = parser.parse_args()
    if not 1 <= args.depth <= 65 or not 0 <= args.size <= 8*1024**2 or args.size*args.depth > 256*1024**2:
        parser.error("choose at most 65 segments and 256 MiB")
    with tempfile.TemporaryDirectory() as tmp:
        verify(Path(tmp),args.depth,args.size)
