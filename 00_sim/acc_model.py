"""Accelerator data-layout contract and schedule-level behavioral model.

Implements docs/architecture_plan.md sections 2, 4, 5 and 6:
  * IFMAP SRAM image  : 64-bit words, addr = {cg[1:0], y[3:0], x[3:0]},
                        byte i = channel 8*cg + i (byte 0 = bits [7:0]).
  * WEIGHT SRAM image : 64-bit words in consumption order (see pack_weight).
  * emulate()         : replays the hardware tile / reduction loops using only
                        the SRAM images, so it checks the layout contract and
                        the loop order independently of conv_ref.py.
Pure Python (standard library only). Tensors are nested lists, see conv_ref.py.
"""

# ---------------------------------------------------------------------------
# Hardware constants
# ---------------------------------------------------------------------------
N = 8                   # PE array is N x N; channel group size is also N
DATA_BITS = 8
ACC_BITS = 32
WORD_BITS = N * DATA_BITS
MAX_H = 16
MAX_W = 16
MAX_CIN = 32
MAX_COUT = 32
MAX_CG = MAX_CIN // N
IFMAP_DEPTH = MAX_CG * MAX_H * MAX_W            # 1024
WEIGHT_DEPTH = (MAX_COUT // N) * 9 * MAX_CIN    # 1152
IFMAP_ADDR_BITS = 10
WEIGHT_ADDR_BITS = 11

MODE_CODE = {'std': 0, 'dw': 1, 'pw': 2}
# Cycle count of the RTL with the paced output stream (docs/chip_io_plan.md
# section 4.2): every tile takes RED + TILE_OVERHEAD + N_drain cycles
# (feeder latency 4, skew 2(N-1), the cycle after the last drain), with
# N_drain = valid rows * valid lanes + invalid rows, plus LAYER_OVERHEAD from
# start to done.
TILE_OVERHEAD = 4 + 2 * (N - 1)
LAYER_OVERHEAD = 1


def ceil_div(a, b):
    return -(-a // b)


class LayerConfig(object):
    """Runtime configuration of one convolution layer."""

    def __init__(self, mode, h, w, cin, cout, pad):
        self.mode = mode
        self.h = h
        self.w = w
        self.cin = cin
        self.cout = cin if mode == 'dw' else cout
        self.pad = pad
        self.validate()

    @property
    def k(self):
        return 1 if self.mode == 'pw' else 3

    @property
    def oh(self):
        return self.h + 2 * self.pad - self.k + 1

    @property
    def ow(self):
        return self.w + 2 * self.pad - self.k + 1

    @property
    def num_pixels(self):
        return self.oh * self.ow

    @property
    def cg(self):
        return ceil_div(self.cin, N)

    @property
    def num_pixel_tiles(self):
        return ceil_div(self.num_pixels, N)

    @property
    def num_oc_tiles(self):
        return self.cg if self.mode == 'dw' else ceil_div(self.cout, N)

    @property
    def red(self):
        """Reduction length (cycles of streaming) per tile."""
        if self.mode == 'dw':
            return 9 * N
        return self.k * self.k * N * self.cg

    @property
    def macs(self):
        per_out = self.k * self.k * (1 if self.mode == 'dw' else self.cin)
        return self.num_pixels * self.cout * per_out

    @property
    def num_tiles(self):
        return self.num_pixel_tiles * self.num_oc_tiles

    @property
    def est_cycles(self):
        noc = self.cin if self.mode == 'dw' else self.cout
        total = LAYER_OVERHEAD
        for pt in range(self.num_pixel_tiles):
            rows = min(N, self.num_pixels - N * pt)
            for ot in range(self.num_oc_tiles):
                lanes = min(N, noc - N * ot)
                total += self.red + TILE_OVERHEAD + rows * lanes + (N - rows)
        return total

    @property
    def weight_words(self):
        if self.mode == 'dw':
            return self.cg * 9
        return self.num_oc_tiles * self.red

    def validate(self):
        if self.mode not in MODE_CODE:
            raise ValueError('unknown mode %r' % self.mode)
        if not (1 <= self.h <= MAX_H and 1 <= self.w <= MAX_W):
            raise ValueError('H/W must be in 1..%d' % MAX_H)
        if not (1 <= self.cin <= MAX_CIN and 1 <= self.cout <= MAX_COUT):
            raise ValueError('Cin/Cout must be in 1..%d' % MAX_CIN)
        if self.pad not in (0, 1):
            raise ValueError('padding must be 0 or 1')
        if self.mode == 'pw' and self.pad != 0:
            raise ValueError('pointwise requires padding 0')
        if self.oh <= 0 or self.ow <= 0:
            raise ValueError('padded input smaller than kernel')

    def config_line(self):
        """Integers read by the testbench with $fscanf (see docs/test_vectors.md)."""
        vals = [MODE_CODE[self.mode], self.h, self.w, self.cin, self.cout, self.pad,
                self.oh, self.ow, self.num_pixels * self.cout, self.weight_words]
        return ' '.join(str(v) for v in vals)

    def describe(self):
        return ('%s H=%d W=%d Cin=%d Cout=%d pad=%d -> OH=%d OW=%d'
                % (self.mode.upper(), self.h, self.w, self.cin, self.cout, self.pad, self.oh, self.ow))


# ---------------------------------------------------------------------------
# SRAM packing
# ---------------------------------------------------------------------------
def _pack_bytes(values):
    """Pack N signed int8 values into one unsigned 64-bit word, byte 0 = LSB."""
    word = 0
    for i, v in enumerate(values):
        word |= (int(v) & 0xFF) << (DATA_BITS * i)
    return word


def ifmap_addr(cg, y, x):
    return (cg << 8) | (y << 4) | x


def pack_ifmap(cfg, x):
    """x: x[y][x][c] (H, W, Cin) -> list of IFMAP_DEPTH words."""
    assert (len(x), len(x[0]), len(x[0][0])) == (cfg.h, cfg.w, cfg.cin)
    words = [0] * IFMAP_DEPTH
    for cg in range(cfg.cg):
        for y in range(cfg.h):
            for xx in range(cfg.w):
                vals = [x[y][xx][N * cg + i] if N * cg + i < cfg.cin else 0 for i in range(N)]
                words[ifmap_addr(cg, y, xx)] = _pack_bytes(vals)
    return words


def pack_weight(cfg, w):
    """Weights in consumption order -> list of WEIGHT_DEPTH words.

    STD: w[m][n][c][o] (3,3,Cin,Cout); order cot -> cg -> m -> n -> c_lo, byte j = oc 8*cot+j
    PW : w[0][0][c][o] (1,1,Cin,Cout); order cot -> cg -> c_lo,          byte j = oc 8*cot+j
    DW : w[m][n][c]    (3,3,Cin)     ; order cg -> m -> n,               byte j = channel 8*cg+j
    """
    words = [0] * WEIGHT_DEPTH
    addr = 0
    if cfg.mode == 'dw':
        assert (len(w), len(w[0]), len(w[0][0])) == (3, 3, cfg.cin)
        for cg in range(cfg.cg):
            for m in range(3):
                for n in range(3):
                    vals = [w[m][n][N * cg + j] if N * cg + j < cfg.cin else 0 for j in range(N)]
                    words[addr] = _pack_bytes(vals)
                    addr += 1
    else:
        k = cfg.k
        assert (len(w), len(w[0]), len(w[0][0]), len(w[0][0][0])) == (k, k, cfg.cin, cfg.cout)
        for cot in range(cfg.num_oc_tiles):
            for cg in range(cfg.cg):
                for m in range(k):
                    for n in range(k):
                        for c_lo in range(N):
                            c = N * cg + c_lo
                            vals = [w[m][n][c][N * cot + j]
                                    if c < cfg.cin and N * cot + j < cfg.cout else 0
                                    for j in range(N)]
                            words[addr] = _pack_bytes(vals)
                            addr += 1
    assert addr == cfg.weight_words <= WEIGHT_DEPTH
    return words


def _unpack_bytes(word):
    """64-bit word -> list of N signed int8 values, byte 0 first."""
    out = []
    for i in range(N):
        b = (word >> (DATA_BITS * i)) & 0xFF
        out.append(b - 256 if b >= 128 else b)
    return out


# ---------------------------------------------------------------------------
# Schedule-level behavioral model
# ---------------------------------------------------------------------------
def emulate(cfg, ifmap_words, weight_words):
    """Replay the hardware loops using only the SRAM images.

    Returns (y, stream): y is the flat HWC output list (pixel*Cout + oc);
    stream is the ordered list of output beats (pixel, oc_base, lanes, mask)
    as the downward drain produces them (row N-1 first).
    """
    k, pad = cfg.k, cfg.pad
    num_pix = cfg.num_pixels
    ib = [_unpack_bytes(v) for v in ifmap_words]
    wb = [_unpack_bytes(v) for v in weight_words]
    y = [None] * (num_pix * cfg.cout)
    stream = []
    # Output coordinate of the next pixel, advanced without any division.
    next_oy, next_ox = 0, 0
    for pt in range(cfg.num_pixel_tiles):
        rows = []
        for r in range(N):
            rows.append((N * pt + r < num_pix, next_oy, next_ox))
            next_ox += 1
            if next_ox == cfg.ow:
                next_ox = 0
                next_oy += 1
        for ot in range(cfg.num_oc_tiles):
            acc = [[0] * N for _ in range(N)]
            for s in range(cfg.red):
                ks, c_lo = divmod(s, N)
                if cfg.mode == 'dw':
                    cg = ot
                    m, n = divmod(ks, 3)
                else:
                    cg, rem = divmod(ks, k * k)
                    m, n = divmod(rem, k)
                chan_ok = N * cg + c_lo < cfg.cin
                if cfg.mode == 'dw':
                    b = [0] * N
                    b[c_lo] = wb[cg * 9 + ks][c_lo]
                else:
                    b = wb[ot * cfg.red + s]
                for r, (valid, oy, ox) in enumerate(rows):
                    iy, ix = oy + m - pad, ox + n - pad
                    if valid and chan_ok and 0 <= iy < cfg.h and 0 <= ix < cfg.w:
                        a = ib[ifmap_addr(cg, iy, ix)][c_lo]
                        if a:
                            acc[r] = [v + a * bj for v, bj in zip(acc[r], b)]
            # Downward drain: bottom row leaves first.
            for d in range(N):
                r = N - 1 - d
                p = N * pt + r
                if p >= num_pix:
                    continue
                mask = [N * ot + j < cfg.cout for j in range(N)]
                stream.append((p, N * ot, list(acc[r]), mask))
                for j in range(N):
                    if mask[j]:
                        idx = p * cfg.cout + N * ot + j
                        assert y[idx] is None, 'output written twice'
                        y[idx] = acc[r][j]
    assert None not in y, 'some outputs never produced'
    lo, hi = -(1 << (ACC_BITS - 1)), (1 << (ACC_BITS - 1)) - 1
    assert min(y) >= lo and max(y) <= hi, 'INT32 accumulator overflow'
    return y, stream


def flatten3(t):
    """Nested [a][b][c] list -> flat list in C order (e.g. HWC)."""
    return [v for plane in t for row in plane for v in row]


def flatten4(t):
    return [v for a in t for b in a for c in b for v in c]
