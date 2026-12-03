# callees.py TRACE.xml "frame substring" [depth] : what the matching frame spends its time in (next frames toward the leaf)
import sys, collections, xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot(); want = sys.argv[2]; depth = int(sys.argv[3]) if len(sys.argv) > 3 else 1
ids = {e.get('id'): e for e in root.iter() if e.get('id')}
R = lambda e: ids[e.get('ref')] if e.get('ref') else e
out = collections.Counter(); callers = collections.Counter(); n = 0
for row in root.iter('row'):
    bt = next((R(c) for c in row if R(c).tag == 'tagged-backtrace'), None)
    if bt is None: continue
    fr = [R(f).get('name') or '?' for f in bt if R(f).tag == 'frame']
    for i, f in enumerate(fr):
        if want in f:
            n += 1
            out[" < ".join(x[:70] for x in fr[max(0, i - depth):i]) or "(self)"] += 1
            if i + 1 < len(fr): callers[fr[i + 1][:90]] += 1
            break
print(f"{n} samples in '{want}'")
for k, v in out.most_common(18): print(f"{v:6}  {k}")
print("-- callers"); [print(f"{v:6}  {k}") for k, v in callers.most_common(6)]
