#!/usr/bin/env python3
"""Builds a broken section seam into a Matroska file, the way the converter wrote it at section boundaries:
at every given position (seconds) the last AC-3 frame before it is cut to half ("ac3 incomplete frame"), only the
second half of the next one remains, without sync, and the third gets its timestamp ("non monotonically increasing
dts"). That is how the seam in dat-995 looked at 1500 and 1800 s.

All sizes and positions stay the same: the SimpleBlock keeps the width of its size field, the cut-off rest becomes
an EBML Void. Cues and SeekHead therefore still match.

    scripts/broken-seam.py in.mkv out.mkv 20 40
(scripts/test-files.sh writes TestData/dvd_broken_seam.mkv with it)
"""
import sys

SEGMENT, CLUSTER, TRACKS, TRACK_ENTRY, TRACK_NUMBER, TRACK_TYPE = 0x18538067, 0x1F43B675, 0x1654AE6B, 0xAE, 0xD7, 0x83
INFO, TIMESTAMP_SCALE, TIMESTAMP, SIMPLE_BLOCK, VOID = 0x1549A966, 0x2AD7B1, 0xE7, 0xA3, 0xEC


def vint(b, i):
    """(value, width) of an EBML size at i"""
    first = b[i]
    w = 1
    while w <= 8 and not first & (0x80 >> (w - 1)):
        w += 1
    v = first & (0xFF >> w)
    for k in range(1, w):
        v = (v << 8) | b[i + k]
    if v == (1 << (7 * w)) - 1:
        v = None  # unknown size
    return v, w


def ebml_id(b, i):
    first = b[i]
    w = 1
    while not first & (0x80 >> (w - 1)):
        w += 1
    return int.from_bytes(b[i:i + w], "big"), w


def elements(b, start, end):
    i = start
    while i < end:
        eid, iw = ebml_id(b, i)
        size, sw = vint(b, i + iw)
        data = i + iw + sw
        size = (end - data) if size is None else size
        yield eid, i, data, size
        i = data + size


def uint(b, i, n):
    return int.from_bytes(b[i:i + n], "big")


def size_field(v, w):
    """EBML size v with fixed width w"""
    return ((1 << (7 * w)) | v).to_bytes(w, "big") if w < 8 else bytes([1]) + v.to_bytes(7, "big")


def shorten(b, a, d, size, header, cut, front):
    """Shorten the SimpleBlock at a (data at d) by cut bytes: at the end, or at the front (the first cut bytes of the
    frame). The size field keeps its width, the freed bytes become an EBML Void."""
    if front:
        b[d + header:d + size - cut] = b[d + header + cut:d + size]
    _, sw = vint(b, a + 1)  # SimpleBlock ID A3 is one byte
    new = size - cut
    b[a + 1:a + 1 + sw] = size_field(new, sw)
    void = d + new
    if cut - 2 < 127:
        b[void:void + cut] = bytes([VOID, 0x80 | (cut - 2)]) + bytes(cut - 2)
    else:
        b[void:void + cut] = bytes([VOID]) + size_field(cut - 9, 8) + bytes(cut - 9)


def main():
    source, target, *positions = sys.argv[1:]
    b = bytearray(open(source, "rb").read())
    positions = sorted(float(s) for s in positions)
    _, hw = ebml_id(b, 0)
    hs, hsw = vint(b, hw)
    seg = hw + hsw + hs
    sid, siw = ebml_id(b, seg)
    assert sid == SEGMENT, "no segment"
    ss, ssw = vint(b, seg + siw)
    s0 = seg + siw + ssw
    s1 = len(b) if ss is None else s0 + ss
    scale, audio = 1_000_000, None
    blocks = []  # (time_ms, block_start, data, size, cluster_ts, number_width)
    for eid, _, d, size in elements(b, s0, s1):
        if eid == INFO:
            for e2, _, d2, z2 in elements(b, d, d + size):
                if e2 == TIMESTAMP_SCALE:
                    scale = uint(b, d2, z2)
        elif eid == TRACKS:
            for e2, _, d2, z2 in elements(b, d, d + size):
                if e2 != TRACK_ENTRY:
                    continue
                nr = kind = None
                for e3, _, d3, z3 in elements(b, d2, d2 + z2):
                    if e3 == TRACK_NUMBER:
                        nr = uint(b, d3, z3)
                    elif e3 == TRACK_TYPE:
                        kind = uint(b, d3, z3)
                if kind == 2 and audio is None:
                    audio = nr
        elif eid == CLUSTER:
            cts = 0
            for e2, a2, d2, z2 in elements(b, d, d + size):
                if e2 == TIMESTAMP:
                    cts = uint(b, d2, z2)
                elif e2 == SIMPLE_BLOCK:
                    nr, nw = vint(b, d2)
                    if nr != audio:
                        continue
                    rel = int.from_bytes(b[d2 + nw:d2 + nw + 2], "big", signed=True)
                    blocks.append(((cts + rel) * scale / 1e6, a2, d2, z2, cts, nw))
    assert audio is not None and blocks, "no audio track"
    for t in positions:
        ms = t * 1000
        k = max(i for i, x in enumerate(blocks) if x[0] < ms)
        while k + 2 < len(blocks) and blocks[k + 2][4] != blocks[k][4]:
            k -= 1  # successors in the same cluster, so that the relative timestamp fits
        when, a, d, size, cts, nw = blocks[k]
        flags = b[d + nw + 2]
        assert flags & 0x06 == 0, "lacing is not supported"
        header = nw + 3
        frame = size - header
        cut = frame // 2
        if cut < 2:
            continue
        shorten(b, a, d, size, header, cut, front=False)
        # Second block: only the rest of a frame, without sync (cut at the front)
        z1, a1, d1, s1, cts1, nw1 = blocks[k + 1]
        shorten(b, a1, d1, s1, nw1 + 3, (s1 - nw1 - 3) // 2, front=True)
        # Third block: the same timestamp as the second
        _, _, d2, _, cts2, nw2 = blocks[k + 2]
        rel = round(z1 * 1e6 / scale) - cts2
        b[d2 + nw2:d2 + nw2 + 2] = rel.to_bytes(2, "big", signed=True)
        print(f"{t:.1f} s: audio block {when / 1000:.3f} s shortened to {frame - cut} of {frame} bytes, "
              f"{z1 / 1000:.3f} s without sync, {blocks[k + 2][0] / 1000:.3f} s set to {z1 / 1000:.3f} s")
    open(target, "wb").write(b)


if __name__ == "__main__":
    main()
