import numpy as np, collections, sys
DD = sys.argv[1] if len(sys.argv) > 1 else 'dumps/dump2'
D = np.fromfile(DD + '/data.bin', dtype=np.uint32)
P = np.fromfile(DD + '/prims.bin', dtype=np.uint32)
F = D.view(np.float32)
T3 = ['TRI','LAYER','CYL','CONE','RSEG','PLANE','DUMMY']
S2 = ['CIRCLE','CSG','POLYGON','DUMMY','POLY4','RING','RSEG','TRI']
c3 = collections.Counter(); c2 = collections.Counter(); cA = collections.Counter()
nBs = []; polyOpen = []; polySegs = []; grids = 0
def poly_stats(o):
    nOpen, nOut, nHol = D[o+1], D[o+2], D[o+3]
    c = o + 4 + nOpen*8; segs = 0
    for i in range(nOut+nHol):
        segs += D[c]; c += 1 + D[c]*4
    return nOpen, nOut+nHol, segs
seen = set()
for o in P:
    if o in seen: continue
    seen.add(o)
    t = D[o]; c3[T3[t]] += 1
    if t == 1:
        s = D[o+12]; st = D[s]; c2[S2[st]] += 1
        if st == 1:
            a = D[s+1]; nB = D[s+2]; nBs.append(nB); cA[S2[D[a]]] += 1
            g = s + 3 + nB
            if D[g] > 0: grids += 1
            if D[a] == 2:
                no, nc, sg = poly_stats(a); polyOpen.append(no); polySegs.append(sg)
        elif st == 2:
            no, nc, sg = poly_stats(s); polyOpen.append(no); polySegs.append(sg)
print('objetos 3D:', dict(c3))
print('formas 2D de LAYER:', dict(c2))
print('CSG: A =', dict(cA), ' con rejilla:', grids)
if nBs:
    a = np.array(nBs); print('nB por CSG: n=%d media=%.1f p50=%d p90=%d max=%d suma=%d' % (len(a), a.mean(), np.median(a), np.percentile(a,90), a.max(), a.sum()))
if polySegs:
    s = np.array(polySegs); o = np.array(polyOpen)
    print('POLYGON: n=%d  segmentos contorno media=%.0f p90=%d max=%d | open segs media=%.0f max=%d' % (len(s), s.mean(), np.percentile(s,90), s.max(), o.mean(), o.max()))
