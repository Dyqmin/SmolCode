# agg.py TRACE.xml [N] : summarize a time-profile export: threads, top leaf frames, top app frames (inclusive)
import sys, re, collections, xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot(); N = int(sys.argv[2]) if len(sys.argv) > 2 else 25
ids = {e.get('id'): e for e in root.iter() if e.get('id')}
def resolve(e):
    r = e.get('ref')
    if r: return ids[r]
    if e.get('id'): ids[e.get('id')] = e
    return e
leaf = collections.Counter(); incl = collections.Counter(); thr = collections.Counter(); total = 0
for row in root.iter('row'):
    t = None; bt = None; w = 1
    for c in row:
        c = resolve(c)
        if c.tag == 'thread': t = c.get('fmt')
        if c.tag in ('backtrace','tagged-backtrace'): bt = c
        if c.tag == 'weight': w = int(c.text or 1) if c.text and c.text.isdigit() else 1
    if bt is None: continue
    frames = []
    for f in bt:
        f = resolve(f)
        if f.tag == 'frame':
            name = f.get('name') or '?'
            bin_ = f.find('binary'); b = resolve(bin_).get('name') if bin_ is not None else ''
            frames.append((name, b))
    total += 1; thr[re.sub(r'0x[0-9a-f]+|\(\d+\)', '', t or '?').strip()] += 1
    if frames: leaf[f"{frames[0][0][:110]} [{frames[0][1]}]"] += 1
    seen = set()
    for n, b in frames:
        if b in ('SmolCode',) and n not in seen: seen.add(n); incl[n[:140]] += 1
print(f"samples={total} (1 ms each)")
print("-- threads"); [print(f"{v:6} {k[:90]}") for k, v in thr.most_common(6)]
print("-- leaf"); [print(f"{v:6} {k}") for k, v in leaf.most_common(N)]
print("-- app frames (inclusive)"); [print(f"{v:6} {k}") for k, v in incl.most_common(N)]
