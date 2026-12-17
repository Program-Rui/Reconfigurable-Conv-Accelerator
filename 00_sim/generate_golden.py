"""Generate golden test vectors for the reconfigurable convolution accelerator.

Usage:
  python generate_golden.py                    # all cases in test_cases.py
  python generate_golden.py --case pdf_std     # selected cases (repeatable)
  python generate_golden.py --custom my_case --mode std --height 8 --width 8 \
                            --cin 8 --cout 8 --padding 1
  python generate_golden.py --check-only       # run all checks, write nothing

Every case is checked three ways before any file is written:
  1. loop reference (conv_ref.reference)
  2. im2col cross-check (conv_ref.cross_check)
  3. hardware-schedule model on the packed SRAM images (acc_model.emulate)

Output layout is described in docs/test_vectors.md.
Requires only Python 3.6+ (standard library; no NumPy). Data comes from
random.Random(seed).getrandbits(), whose stream is stable across Python 3
versions, so every machine produces identical vectors.
"""
import argparse
import os
import random
import sys
import zlib

import acc_model as am
import conv_ref
from test_cases import CASES

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
DEFAULT_OUT = os.path.join(SCRIPT_DIR, 'golden_data')


def make_data(cfg, data_kind, seed):
    """Return nested-list tensors x (H,W,Cin) and w (HWIO, or (3,3,Cin) for DW)."""
    rng = random.Random(seed)

    def val():
        if data_kind == 'extreme':
            return 127 if rng.getrandbits(1) else -128
        v = rng.getrandbits(8)                  # uniform over the full INT8 range
        return v - 256 if v >= 128 else v

    def draw(shape):
        if len(shape) == 1:
            return [val() for _ in range(shape[0])]
        return [draw(shape[1:]) for _ in range(shape[0])]

    x = draw((cfg.h, cfg.w, cfg.cin))
    if cfg.mode == 'dw':
        w = draw((3, 3, cfg.cin))
    else:
        w = draw((cfg.k, cfg.k, cfg.cin, cfg.cout))
    return x, w


def build_case(name, mode, h, w, cin, cout, pad, data_kind, seed_offset=0):
    cfg = am.LayerConfig(mode, h, w, cin, cout, pad)
    seed = (zlib.crc32(name.encode()) + seed_offset) & 0x7FFFFFFF
    x, wt = make_data(cfg, data_kind, seed)

    y_ref = conv_ref.reference(mode, x, wt, pad)
    conv_ref.cross_check(mode, x, wt, y_ref, pad)
    y_flat = am.flatten3(y_ref)             # HWC: (oy*OW + ox)*Cout + oc
    assert len(y_flat) == cfg.num_pixels * cfg.cout

    ifmap_words = am.pack_ifmap(cfg, x)
    weight_words = am.pack_weight(cfg, wt)
    y_hw, stream = am.emulate(cfg, ifmap_words, weight_words)
    assert y_hw == y_flat, 'SRAM-schedule model differs from reference'
    assert len(stream) == cfg.num_pixels * cfg.num_oc_tiles

    return {
        'name': name, 'cfg': cfg, 'seed': seed, 'data_kind': data_kind,
        'x': x, 'w': wt, 'y': y_flat,
        'ifmap_words': ifmap_words, 'weight_words': weight_words,
    }


def _write_lines(path, lines):
    with open(path, 'w', newline='\n') as f:
        f.write('\n'.join(lines) + '\n')


def write_case(case, out_dir):
    cfg = case['cfg']
    d = os.path.join(out_dir, case['name'])
    if not os.path.isdir(d):
        os.makedirs(d)
    mask32 = (1 << am.ACC_BITS) - 1
    y_flat = case['y']                      # HWC order: (oy*OW + ox)*Cout + oc
    w_flat = am.flatten3(case['w']) if cfg.mode == 'dw' else am.flatten4(case['w'])

    _write_lines(os.path.join(d, 'config.txt'), [cfg.config_line()])
    _write_lines(os.path.join(d, 'ifmap_sram.hex'), ['%016X' % v for v in case['ifmap_words']])
    _write_lines(os.path.join(d, 'weight_sram.hex'), ['%016X' % v for v in case['weight_words']])
    _write_lines(os.path.join(d, 'golden_out.hex'), ['%08X' % (v & mask32) for v in y_flat])
    _write_lines(os.path.join(d, 'golden_out.txt'), ['%d' % v for v in y_flat])
    _write_lines(os.path.join(d, 'input_fmap.txt'), ['%d' % v for v in am.flatten3(case['x'])])
    _write_lines(os.path.join(d, 'weight.txt'), ['%d' % v for v in w_flat])

    w_shape = '(3, 3, Cin) HWC' if cfg.mode == 'dw' else '(K, K, Cin, Cout) HWIO'
    _write_lines(os.path.join(d, 'README.txt'), [
        'Case: %s' % case['name'],
        'Layer: %s' % cfg.describe(),
        'Data: %s, seed %d' % (case['data_kind'], case['seed']),
        'config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = %s' % cfg.config_line(),
        'ifmap_sram.hex : %d x 64-bit words, addr = {cg, y, x}' % am.IFMAP_DEPTH,
        'weight_sram.hex: %d x 64-bit words, %d used, consumption order' % (am.WEIGHT_DEPTH, cfg.weight_words),
        'golden_out.hex : %d x 32-bit words, HWC (pixel*Cout + oc)' % (cfg.num_pixels * cfg.cout),
        'input_fmap.txt : signed decimal, (H, W, Cin) HWC',
        'weight.txt     : signed decimal, %s' % w_shape,
        'Pixel tiles %d, channel tiles %d, reduction %d, MACs %d, est. cycles %d'
        % (cfg.num_pixel_tiles, cfg.num_oc_tiles, cfg.red, cfg.macs, cfg.est_cycles),
        'Checks: loop reference == im2col == SRAM-schedule model: PASS',
    ])


def summary_line(case):
    cfg = case['cfg']
    util = 100.0 * cfg.macs / (cfg.est_cycles * am.N * am.N)
    return '%-12s %-40s tiles=%-4d red=%-4d macs=%-8d est_cycles=%-6d util=%5.1f%%' % (
        case['name'], cfg.describe(), cfg.num_tiles, cfg.red, cfg.macs, cfg.est_cycles, util)


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--out', default=DEFAULT_OUT, help='output directory (default: 00_sim/golden_data)')
    p.add_argument('--case', action='append', default=[], help='case name from test_cases.py (repeatable)')
    p.add_argument('--seed-offset', type=int, default=0, help='added to every per-case seed')
    p.add_argument('--check-only', action='store_true', help='run all checks without writing files')
    p.add_argument('--custom', metavar='NAME', help='generate one custom case with the options below')
    p.add_argument('--mode', choices=sorted(am.MODE_CODE), default='std')
    p.add_argument('--height', type=int, default=8)
    p.add_argument('--width', type=int, default=8)
    p.add_argument('--cin', type=int, default=8)
    p.add_argument('--cout', type=int, default=8)
    p.add_argument('--padding', type=int, default=1)
    p.add_argument('--data', choices=['random', 'extreme'], default='random')
    a = p.parse_args(argv)

    if a.custom:
        if a.custom in CASES:
            p.error('custom name %r clashes with a predefined case' % a.custom)
        specs = [(a.custom, (a.mode, a.height, a.width, a.cin, a.cout, a.padding, a.data))]
    else:
        names = a.case or list(CASES)
        unknown = [n for n in names if n not in CASES]
        if unknown:
            p.error('unknown case(s): %s' % ', '.join(unknown))
        specs = [(n, CASES[n]) for n in names]

    # Build and verify everything first so a failure writes nothing.
    built = []
    for name, spec in specs:
        try:
            built.append(build_case(name, *spec, seed_offset=a.seed_offset))
        except (AssertionError, ValueError) as e:
            print('FAIL %s: %s' % (name, e))
            return 1
        print('PASS ' + summary_line(built[-1]))

    checksum = data_checksum(built)
    if a.check_only:
        print('ALL %d CASES PASSED (check only, nothing written), DATA CHECKSUM %08X' % (len(built), checksum))
        return 0

    for case in built:
        write_case(case, a.out)
    if not a.custom and not a.case:
        _write_lines(os.path.join(a.out, 'case_list.txt'), [c['name'] for c in built])
        _write_lines(os.path.join(a.out, 'summary.txt'),
                     [summary_line(c) for c in built] + ['DATA CHECKSUM %08X' % checksum])
    print('ALL %d CASES PASSED, DATA CHECKSUM %08X, written to %s' % (len(built), checksum, a.out))
    return 0


def data_checksum(built):
    """CRC32 over every case's SRAM images and golden output.

    Compare this value across machines to confirm identical test vectors.
    """
    crc = 0
    for case in built:
        words = case['ifmap_words'] + case['weight_words'] + [v & 0xFFFFFFFF for v in case['y']]
        crc = zlib.crc32(case['name'].encode(), crc)
        crc = zlib.crc32(' '.join('%X' % v for v in words).encode(), crc)
    return crc & 0xFFFFFFFF


if __name__ == '__main__':
    sys.exit(main())
