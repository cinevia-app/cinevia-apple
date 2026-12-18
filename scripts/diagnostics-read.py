#!/usr/bin/env python3
"""Reads the app's DIAGNOSE/SEQUENCE/PROBE/SUBTITLE lines (launch argument -diagnose) and prints them as a table.

The line prefixes are the app's log output (LaunchArguments.swift) and stay as the app writes them."""
import json, sys

DIAGNOSTICS, PASS_THROUGH = 'DIAGNOSE ', ('SEQUENCE', 'PROBE', 'SUBTITLE')

for line in sys.stdin:
    line = line.strip()
    if line.startswith(DIAGNOSTICS):
        d = json.loads(line[len(DIAGNOSTICS):])
        print('t=%6.2f rate=%-3s %-8s V enq=%3d hid=%2d q=%2d | A enq=%3d drop=%2d q=%3d | vr=%-9s ar=%-9s ready=%-5s image=%s %s %s | %s | %s%s' % (
            d['time'], d['rate'], d['state'][:8], d['videoEnqueued'], d['videoHidden'], d['videoQueued'],
            d['audioEnqueued'], d['audioDropped'], d['audioQueued'], d['videoRendererStatus'], d['audioRendererStatus'],
            d['readyForDisplay'], d.get('displayedPixelFormat'), d.get('displayedSize'), d.get('displayedTransfer'),
            d.get('videoFormat'), d.get('audioFormat'),
            ''.join(' ERROR %s=%s' % (k, d[k]) for k in ('videoRendererError', 'audioRendererError', 'feederFailure', 'videoProblem') if d.get(k))))
        io = d.get('io') or {}
        if d.get('ahead') is not None or d.get('stalls') or io.get('waits'):
            print('         ahead %s s, buffering=%s, stalls %s | waited %.0f ms (%s×), prefetched %s, used %s, canceled %s' % (
                None if d.get('ahead') is None else round(d['ahead'], 2), d.get('buffering'), d.get('stalls'),
                io.get('waitMs', 0), io.get('waits'), io.get('prefetchStarted'), io.get('prefetchUsed'), io.get('prefetchCancelled')))
        if d.get('subtitleTrack') is not None:
            st = d.get('subtitles') or {}
            print('         subtitles #%s: %s | text cues %s, PGS %s decoded/%s held/%s errors%s' % (
                d['subtitleTrack'], json.dumps(d.get('subtitleText'), ensure_ascii=False), st.get('textCues'),
                st.get('pgsDecoded'), st.get('pgsHeld'), st.get('pgsErrors'), ' | PGS ' + d['pgs'] if d.get('pgs') else ''))
            if d.get('subtitleImage'):
                print('         image subtitle shown: %s' % d['subtitleImage'])
        if d.get('audioDecoder') or d.get('audioChoice') or d.get('audioNotPlayable'):
            print('         audio: choice %s | %s | not playable: %s' % (d.get('audioChoice'), d.get('audioDecoder') or '-', '; '.join(d.get('audioNotPlayable') or []) or '-'))
    elif line.startswith(PASS_THROUGH):
        print(line)
