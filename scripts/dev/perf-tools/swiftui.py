# swiftui.py EXPORT.xml [N] : SwiftUI updates (xctrace "swiftui-updates" export) by description, total time
import sys, collections, xml.etree.ElementTree as ET
ids = {}; cnt = collections.Counter(); dur = collections.Counter(); n = 0
for ev, e in ET.iterparse(sys.argv[1], events=('end',)):
    if e.tag != 'row': continue
    cells = []
    for c in e:
        if c.get('ref'): c = ids.get(c.get('ref'), c)
        elif c.get('id'): ids[c.get('id')] = c
        cells.append(c)
    d = int(cells[1].text or 0); desc = cells[5].get('fmt') or ''; name = cells[9].get('fmt') or ''
    key = desc[:120]
    cnt[key] += 1; dur[key] += d; n += 1
    for c in list(e): pass
    e.clear()
print("rows", n, "total ms", sum(dur.values())/1e6)
for k, v in dur.most_common(int(sys.argv[2]) if len(sys.argv)>2 else 40): print(f"{v/1e6:8.1f} ms {cnt[k]:7}x  {k}")
