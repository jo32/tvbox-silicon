#!/usr/bin/env python3
"""Offline checks of Music's Sound processing (Docs/music-audio-effects.md), with no third-party packages.

  check-sound-spectrum.py generate <dir>
      Writes the test signals: tones-<rate>.wav (the ten band centres together, each -26 dBFS, 44.1/48/96 kHz),
      noise-48000.wav (pink-ish noise, -12 dBFS RMS, crest near 12 dB), loud-48000.wav (1 kHz at 0 dBFS),
      ebu-48000.wav (1 kHz stereo at -23 dBFS: -23.0 LUFS by EBU Tech 3341) and mono-48000.wav (a mono tone set).

  check-sound-spectrum.py check <in.wav> <out.wav> [--tolerance 0.5]
      Reads <out.wav>.json from `TVBoxProbe --sound-render` and checks: each band centre's gain out/in (Goertzel, both
      channels, after the start) against the curve asked for, offset by the automatic headroom; no sample above the
      ceiling; no click (a sample-to-sample step far above the signal's own). Exits 1 on any failure.
"""
import json
import math
import random
import struct
import sys
import wave

BANDS = [1000 * 2 ** (k - 5) for k in range(10)]


def write_wav(path, rate, channels):
    """channels: lists of float samples, one per channel, written as 32-bit float WAV."""
    frames = len(channels[0])
    data = bytearray()
    for i in range(frames):
        for ch in channels:
            data += struct.pack('<f', ch[i])
    fmt = struct.pack('<HHIIHH', 3, len(channels), rate, rate * 4 * len(channels), 4 * len(channels), 32)
    with open(path, 'wb') as f:
        f.write(b'RIFF' + struct.pack('<I', 4 + 8 + len(fmt) + 8 + len(data)) + b'WAVE')
        f.write(b'fmt ' + struct.pack('<I', len(fmt)) + fmt)
        f.write(b'data' + struct.pack('<I', len(data)) + data)


def read_wav(path):
    """Returns (rate, [channel samples]) for 16-bit PCM or 32-bit float WAV (incl. WAVE_FORMAT_EXTENSIBLE)."""
    with open(path, 'rb') as f:
        blob = f.read()
    assert blob[:4] == b'RIFF' and blob[8:12] == b'WAVE', path
    pos, fmt, data = 12, None, None
    while pos + 8 <= len(blob):
        tag, size = blob[pos:pos + 4], struct.unpack('<I', blob[pos + 4:pos + 8])[0]
        body = blob[pos + 8:pos + 8 + size]
        if tag == b'fmt ':
            fmt = struct.unpack('<HHIIHH', body[:16])
            if fmt[0] == 0xFFFE:
                fmt = (struct.unpack('<H', body[24:26])[0],) + fmt[1:]
        elif tag == b'data':
            data = body
        pos += 8 + size + (size & 1)
    code, nch, rate, _, _, bits = fmt
    if code == 3 and bits == 32:
        values = struct.unpack('<%df' % (len(data) // 4), data[:len(data) // 4 * 4])
    elif code == 1 and bits == 16:
        values = [v / 32768 for v in struct.unpack('<%dh' % (len(data) // 2), data[:len(data) // 2 * 2])]
    else:
        sys.exit(f'{path}: unsupported WAV format {code}/{bits}')
    return rate, [list(values[c::nch]) for c in range(nch)]


def tones(rate, seconds, level_db=-26.0, mono=False):
    amp = 10 ** (level_db / 20)
    n = int(rate * seconds)
    freqs = [f for f in BANDS if f < rate * 0.45]
    phases = [random.Random(i).random() * 2 * math.pi for i in range(len(freqs))]
    left = [sum(amp * math.sin(2 * math.pi * f * i / rate + p) for f, p in zip(freqs, phases)) for i in range(n)]
    return [left] if mono else [left, list(left)]


def generate(folder):
    import os
    os.makedirs(folder, exist_ok=True)
    for rate in (44100, 48000, 96000):
        write_wav(f'{folder}/tones-{rate}.wav', rate, tones(rate, 4))
    write_wav(f'{folder}/mono-48000.wav', 48000, tones(48000, 4, mono=True))
    # Pink-ish noise (Paul Kellet's economy filter), scaled to -12 dBFS RMS.
    rnd = random.Random(7)
    chans = []
    for c in range(2):
        b0 = b1 = b2 = 0.0
        out = []
        for _ in range(48000 * 6):
            w = rnd.uniform(-1, 1)
            b0 = 0.99765 * b0 + w * 0.0990460
            b1 = 0.96300 * b1 + w * 0.2965164
            b2 = 0.57000 * b2 + w * 1.0526913
            out.append(b0 + b1 + b2 + w * 0.1848)
        rms = math.sqrt(sum(v * v for v in out) / len(out))
        chans.append([v / rms * 10 ** (-12 / 20) for v in out])
    write_wav(f'{folder}/noise-48000.wav', 48000, chans)
    loud = [math.sin(2 * math.pi * 1000 * i / 48000) * 0.999 for i in range(48000 * 3)]
    write_wav(f'{folder}/loud-48000.wav', 48000, [loud, list(loud)])
    ebu = [math.sin(2 * math.pi * 1000 * i / 48000) * 10 ** (-23 / 20) for i in range(48000 * 20)]
    write_wav(f'{folder}/ebu-48000.wav', 48000, [ebu, list(ebu)])
    print(f'wrote test signals to {folder}')


def goertzel_db(samples, rate, freq):
    """Level of `freq` in `samples` (dB re full-scale sine), Hann-windowed."""
    n = len(samples)
    k = 2 * math.cos(2 * math.pi * freq / rate)
    s1 = s2 = 0.0
    for i, x in enumerate(samples):
        w = 0.5 - 0.5 * math.cos(2 * math.pi * i / (n - 1))
        s0 = x * w + k * s1 - s2
        s2, s1 = s1, s0
    power = s1 * s1 + s2 * s2 - k * s1 * s2
    amp = 2 * math.sqrt(max(power, 1e-30)) / (n * 0.5)
    return 20 * math.log10(max(amp, 1e-12))


def check(inp, outp, tolerance):
    rate_in, a = read_wav(inp)
    rate_out, b = read_wav(outp)
    report = json.load(open(outp + '.json'))
    failures = []
    assert rate_in == rate_out, 'rates differ'
    rate = rate_in
    print(f"{outp}: {rate} Hz x{len(b)}, tap ran: {report['tapRan']}, headroom gain {report['gain_db']:+.2f} dB, "
          f"{report['realtime']:.0f}x real time")
    if not report['tapRan']:
        failures.append('the tap did not run')
    ceiling = report['ceiling']
    peak = max(max(abs(v) for v in ch) for ch in b)
    print(f'  peak {peak:.4f} ({20 * math.log10(max(peak, 1e-12)):+.2f} dBFS), ceiling {ceiling:.4f}')
    if peak > ceiling + 1e-4:
        failures.append(f'peak {peak:.4f} over the ceiling {ceiling:.4f}')
    # Clicks: the largest step between samples against the input's own largest step, after the start.
    skip = int(rate * 0.2)
    step_in = max(max(abs(ch[i] - ch[i - 1]) for i in range(skip, len(ch))) for ch in a)
    step_out = max(max(abs(ch[i] - ch[i - 1]) for i in range(skip, len(ch))) for ch in b)
    print(f'  largest sample step: in {step_in:.4f}, out {step_out:.4f}')
    if step_out > step_in * 4 + 0.01:
        failures.append(f'a step of {step_out:.4f} (input at most {step_in:.4f}): a click?')
    # Band gains: a steady second from 1.5 s, out against in.
    window = slice(int(rate * 1.5), int(rate * 2.5))
    expected = dict(zip(report['frequencies'], report['response']))
    level = report.get('level_db', 0) or 0
    # Past the ceiling the limiter holds the output down on purpose (a positive preamp is a plain volume boost), so
    # band gains no longer follow the curve: only the ceiling and the click check apply.
    limited = peak >= ceiling * 0.999
    if limited:
        print('  limiter engaged: band gains not compared')
    if not limited and not report.get('effects') and len(a) == len(b):
        worst = 0.0
        rows = []
        for f in report['frequencies']:
            got = sum(goertzel_db(b[c][window], rate, f) - goertzel_db(a[c][window], rate, f) for c in range(len(a))) / len(a)
            shape = expected[f] - report['preamp'] if report['equalizer'] else 0.0
            want = shape + report['gain_db'] + level
            rows.append(f'{f:>7.0f} Hz {got:+6.2f} dB (want {want:+6.2f})')
            worst = max(worst, abs(got - want))
        print('  ' + '\n  '.join(rows))
        print(f'  worst band error {worst:.3f} dB (tolerance {tolerance})')
        if worst > tolerance:
            failures.append(f'band error {worst:.3f} dB')
    if failures:
        print('FAIL: ' + '; '.join(failures))
        return 1
    print('OK')
    return 0


if __name__ == '__main__':
    if len(sys.argv) >= 3 and sys.argv[1] == 'generate':
        generate(sys.argv[2])
    elif len(sys.argv) >= 4 and sys.argv[1] == 'check':
        tol = float(sys.argv[sys.argv.index('--tolerance') + 1]) if '--tolerance' in sys.argv else 0.5
        sys.exit(check(sys.argv[2], sys.argv[3], tol))
    else:
        print(__doc__)
        sys.exit(2)
