#!/usr/bin/env python3
"""Source-only candidate. Assert exact accepted assets; optional second argument checks an extracted app Resources.

Usage: python3 Tests/molecule-resource-checks.py ROOT [EXTRACTED_APP_CONTENTS_RESOURCES]
No PNG transforms, network, runtime writes or application launch. Run only in T1/D4's qualified test lane.
"""
from pathlib import Path
import hashlib
import struct
import sys

ACCEPTED = {
    'mark_glass_dark_2x.png': ((644, 696), 'a804ed5e6b64b9e2bf372ce7a06c503cbfd829537144b0a561f8cf02edc7d044'),
    'mark_glass_light_2x.png': ((644, 696), '39e4ba0e8955917389db93ff0b0e2aa5344729e96be013d16ba319d10a15d66f'),
    'work_dark_64_strip.png': ((1536, 64), 'c6d7c9816f88e86ebba5e10041f577adcaf975777f5110fcf0e56226e7b49cc8'),
    'work_light_64_strip.png': ((1536, 64), 'b99d72dfb63c2f47d399950b24224f85e6352f2eb938e82a169f0622b24c8265'),
    'work_dark_128_strip.png': ((3072, 128), 'f8dda3754cb209a057cd5d3eed2d2286960fa968d6f88df1f0d43650d94ff485'),
    'work_light_128_strip.png': ((3072, 128), 'e2c1c70fa8cb0ac826f0cb83dd6d4e4900e8508ba821ae985ee211a0dbc3c7b3'),
}

def check(folder):
    assert folder.is_dir(), f'missing bundled asset folder: {folder}'
    assert {p.name for p in folder.iterdir()} == set(ACCEPTED), f'asset inventory differs: {folder}'
    for name, (dimensions, sha256) in ACCEPTED.items():
        data = (folder / name).read_bytes()
        assert data[:8] == b'\x89PNG\r\n\x1a\n', f'{name}: PNG signature'
        assert data[12:16] == b'IHDR', f'{name}: first chunk is not IHDR'
        assert struct.unpack('>II', data[16:24]) == dimensions, f'{name}: dimensions'
        assert hashlib.sha256(data).hexdigest() == sha256, f'{name}: accepted bytes changed'
        if 'strip' in name:
            assert dimensions[0] == dimensions[1] * 24, f'{name}: expected24 square cells'

if __name__ == '__main__':
    root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[1]
    check(root / 'Resources' / 'MoleculeMarks')
    if len(sys.argv) > 2:
        check(Path(sys.argv[2]) / 'MoleculeMarks')
    print('PASS exact six molecule PNG identities and dimensions' + ('; extracted bundle included' if len(sys.argv) > 2 else '; source assets only'))
