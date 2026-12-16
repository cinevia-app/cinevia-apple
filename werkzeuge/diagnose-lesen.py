#!/usr/bin/env python3
"""Liest die DIAGNOSE-/ABLAUF-/PROBE-Zeilen der App (Startargument -diagnose) und gibt sie als Tabelle aus."""
import json, sys

for line in sys.stdin:
    line = line.strip()
    if line.startswith('DIAGNOSE '):
        d = json.loads(line[9:])
        print('t=%6.2f rate=%-3s %-8s V enq=%3d verst=%2d ws=%2d | A enq=%3d verw=%2d ws=%3d | vr=%-9s ar=%-9s bereit=%-5s Bild=%s %s %s | %s | %s%s' % (
            d['time'], d['rate'], d['state'][:8], d['videoEnqueued'], d['videoHidden'], d['videoQueued'],
            d['audioEnqueued'], d['audioDropped'], d['audioQueued'], d['videoRendererStatus'], d['audioRendererStatus'],
            d['readyForDisplay'], d.get('displayedPixelFormat'), d.get('displayedSize'), d.get('displayedTransfer'),
            d.get('videoFormat'), d.get('audioFormat'),
            ''.join(' FEHLER %s=%s' % (k, d[k]) for k in ('videoRendererError', 'audioRendererError', 'feederFailure', 'videoProblem') if d.get(k))))
        io = d.get('io') or {}
        if d.get('ahead') is not None or d.get('stalls') or io.get('waits'):
            print('         Vorsprung %s s, puffert=%s, Aussetzer %s | gewartet %.0f ms (%s×), vorausgelesen %s, genutzt %s, abgebrochen %s' % (
                None if d.get('ahead') is None else round(d['ahead'], 2), d.get('buffering'), d.get('stalls'),
                io.get('waitMs', 0), io.get('waits'), io.get('prefetchStarted'), io.get('prefetchUsed'), io.get('prefetchCancelled')))
        if d.get('subtitleTrack') is not None:
            st = d.get('subtitles') or {}
            print('         Untertitel #%s: %s | Text-Cues %s, PGS %s dekodiert/%s gehalten/%s Fehler%s' % (
                d['subtitleTrack'], json.dumps(d.get('subtitleText'), ensure_ascii=False), st.get('textCues'),
                st.get('pgsDecoded'), st.get('pgsHeld'), st.get('pgsErrors'), ' | PGS ' + d['pgs'] if d.get('pgs') else ''))
            if d.get('subtitleImage'):
                print('         Bild-Untertitel angezeigt: %s' % d['subtitleImage'])
        if d.get('audioDecoder') or d.get('audioChoice') or d.get('audioNotPlayable'):
            print('         Ton: Wahl %s | %s | nicht spielbar: %s' % (d.get('audioChoice'), d.get('audioDecoder') or '-', '; '.join(d.get('audioNotPlayable') or []) or '-'))
    elif line.startswith(('ABLAUF', 'PROBE', 'UNTERTITEL')):
        print(line)
