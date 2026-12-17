"""Test matrix (docs/architecture_plan.md section 11.3).

Each entry: name -> (mode, H, W, Cin, Cout, pad, data_kind).
data_kind: 'random' = uniform full INT8 range, 'extreme' = only -128 / 127.
For depthwise, Cout is ignored (output channels = Cin).
"""
from collections import OrderedDict

CASES = OrderedDict([
    # PDF examples: 5x5x4 input, Cout 8, stride 1, padding 0
    ('pdf_std',     ('std', 5, 5, 4, 8, 0, 'random')),
    ('pdf_dw',      ('dw',  5, 5, 4, 4, 0, 'random')),
    ('pdf_pw',      ('pw',  5, 5, 4, 8, 0, 'random')),
    # Previous golden default: 8x8x8 -> 8
    ('base_std',    ('std', 8, 8, 8, 8, 1, 'random')),
    ('base_dw',     ('dw',  8, 8, 8, 8, 1, 'random')),
    ('base_pw',     ('pw',  8, 8, 8, 8, 0, 'random')),
    # OW < 8 so a pixel tile wraps across output rows; Cin/Cout not multiples of 8
    ('narrow_std',  ('std', 3, 7, 5, 3, 1, 'random')),
    ('narrow_dw',   ('dw',  3, 7, 5, 5, 1, 'random')),
    ('narrow_pw',   ('pw',  3, 7, 5, 3, 0, 'random')),
    # Several channel groups with partially filled tiles
    ('odd_ch_std',  ('std', 6, 6, 12, 13, 1, 'random')),
    ('odd_ch_dw',   ('dw',  6, 6, 12, 12, 1, 'random')),
    ('odd_ch_pw',   ('pw',  6, 6, 12, 13, 0, 'random')),
    # Maximum supported layer: address and counter boundaries
    ('max_std',     ('std', 16, 16, 32, 32, 1, 'random')),
    ('max_dw',      ('dw',  16, 16, 32, 32, 1, 'random')),
    ('max_pw',      ('pw',  16, 16, 32, 32, 0, 'random')),
    # Smallest layers: a single output pixel / channel
    ('tiny_std',    ('std', 3, 3, 1, 1, 0, 'random')),
    ('tiny_dw',     ('dw',  1, 1, 3, 3, 1, 'random')),
    ('tiny_pw',     ('pw',  1, 1, 1, 1, 0, 'random')),
    # INT8 extremes, largest-magnitude products
    ('extreme_std', ('std', 4, 4, 8, 8, 1, 'extreme')),
    ('extreme_dw',  ('dw',  4, 4, 8, 8, 1, 'extreme')),
    ('extreme_pw',  ('pw',  4, 4, 32, 8, 0, 'extreme')),
])
