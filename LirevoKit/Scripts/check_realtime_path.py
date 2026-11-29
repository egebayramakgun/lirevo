#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Gerçek zamanlı ses yolunun dış çağrı yapmadığını doğrular (M3-T1, docs/trd.md §4.4).

Release derlemesindeki nesne dosyalarında IOProc'un çalıştırdığı fonksiyonların (`AudioRingWriter.write*` ve
`AudioTapSession.start` içindeki kapanış) dal yer değiştirmelerini (ARM64_RELOC_BRANCH26) listeler. Dış çağrı
olmaması = bellek ayırma, referans sayımı, kilit, Swift concurrency yok. Olumlu kontrol: `AudioTapSession.start`
dış çağrı yapmalıdır (yoksa yöntem bozuk demektir).

Kullanım: swift build -c release --product LirevoKit && python3 Scripts/check_realtime_path.py
"""
import glob, re, subprocess, sys

objects = glob.glob('.build/**/Release/Analysis*.build/**/arm64/', recursive=True)
if not objects:
    sys.exit('Release nesne dosyaları yok: önce `swift build -c release --product LirevoKit`')
O = objects[0]

def demangle(symbol):
    out = subprocess.run(['xcrun', 'swift-demangle', '--simplified', symbol.lstrip('_')], capture_output=True, text=True)
    return out.stdout.strip().split(' ---> ')[-1]

def functions(obj):
    out = subprocess.run(['xcrun', 'nm', f'{O}{obj}.o'], capture_output=True, text=True).stdout
    return [(p[2], demangle(p[2])) for p in (l.split() for l in out.splitlines()) if len(p) == 3 and p[1] in 'Tt']

def external_calls(obj, symbol):
    asm = subprocess.run(['xcrun', 'objdump', '-d', '-r', '--no-show-raw-insn', f'--disassemble-symbols={symbol}', f'{O}{obj}.o'],
                         capture_output=True, text=True).stdout
    return sorted(set(re.findall(r'ARM64_RELOC_BRANCH26\s+(\S+)', asm)))

failures, checked, control = [], 0, False
for obj in ('AudioRingBuffer', 'AudioTap'):
    for symbol, name in functions(obj):
        if name.startswith('AudioTapSession.start(writer'):
            control = bool(external_calls(obj, symbol))
        realtime = name.startswith('AudioRingWriter.') or ('closure #1' in name and 'AudioTapSession.start' in name)
        if not realtime:
            continue
        checked += 1
        calls = [c for c in external_calls(obj, symbol) if 'closure #1 in AudioTapSession.start' not in demangle(c)]
        status = 'yok' if not calls else ', '.join(demangle(c) for c in calls)
        print(f'{name[:90]:90} dış çağrı: {status}')
        if calls:
            failures.append(name)

if not control:
    sys.exit('Olumlu kontrol başarısız: AudioTapSession.start dış çağrı göstermiyor; yöntem güvenilmez.')
if checked < 3:
    sys.exit(f'Beklenen gerçek zamanlı fonksiyonlar bulunamadı ({checked}).')
if failures:
    sys.exit(f'Gerçek zamanlı yolda dış çağrı var: {failures}')
print(f'Tamam: {checked} gerçek zamanlı fonksiyonda dış çağrı yok (olumlu kontrol geçti).')
