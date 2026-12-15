"""Mathematical convolution references (pure Python, standard library only).

Tensors are nested lists:
  input  x[y][x][c]        (HWC)
  weight w[m][n][c][o]     (HWIO, standard / pointwise)
  weight w[m][n][c]        (HWC,  depthwise, depth multiplier 1)
  output y[i][j][o]        (HWC)
Stride is 1. Python integers are unbounded, so the references never overflow;
no bias, activation or quantization.
"""
from operator import mul


def out_size(size, kernel, padding):
    return size + 2 * padding - kernel + 1


def shape3(t):
    return len(t), len(t[0]), len(t[0][0])


def _zeros3(a, b, c):
    return [[[0] * c for _ in range(b)] for _ in range(a)]


def standard_conv(x, w, padding):
    """Loop reference: y[i][j][o] = sum_{m,n,c} x[i+m-p][j+n-p][c] * w[m][n][c][o]."""
    h, wd, cin = shape3(x)
    k = len(w)
    cout = len(w[0][0][0])
    oh, ow = out_size(h, k, padding), out_size(wd, k, padding)
    assert oh > 0 and ow > 0
    y = _zeros3(oh, ow, cout)
    for i in range(oh):
        for j in range(ow):
            acc = y[i][j]
            for m in range(k):
                for n in range(k):
                    iy, ix = i + m - padding, j + n - padding
                    if not (0 <= iy < h and 0 <= ix < wd):
                        continue            # zero padding
                    px = x[iy][ix]
                    wmn = w[m][n]
                    for c in range(cin):
                        xv = px[c]
                        if xv:
                            wc = wmn[c]
                            for o in range(cout):
                                acc[o] += xv * wc[o]
    return y


def depthwise_conv(x, w, padding):
    """Loop reference: y[i][j][c] = sum_{m,n} x[i+m-p][j+n-p][c] * w[m][n][c]."""
    h, wd, cin = shape3(x)
    k = len(w)
    oh, ow = out_size(h, k, padding), out_size(wd, k, padding)
    assert oh > 0 and ow > 0
    y = _zeros3(oh, ow, cin)
    for i in range(oh):
        for j in range(ow):
            acc = y[i][j]
            for m in range(k):
                for n in range(k):
                    iy, ix = i + m - padding, j + n - padding
                    if not (0 <= iy < h and 0 <= ix < wd):
                        continue
                    px = x[iy][ix]
                    wmn = w[m][n]
                    for c in range(cin):
                        acc[c] += px[c] * wmn[c]
    return y


def pointwise_conv(x, w):
    """1x1 convolution as a per-pixel matrix product over the channel axis."""
    h, wd, cin = shape3(x)
    assert len(w) == 1 and len(w[0]) == 1 and len(w[0][0]) == cin
    cols = list(zip(*w[0][0]))              # cols[o][c]
    return [[[sum(map(mul, x[i][j], col)) for col in cols] for j in range(wd)] for i in range(h)]


def reference(mode, x, w, padding):
    if mode == 'std':
        return standard_conv(x, w, padding)
    if mode == 'dw':
        return depthwise_conv(x, w, padding)
    if mode == 'pw':
        assert padding == 0
        return pointwise_conv(x, w)
    raise ValueError(mode)


def _patch(x, i, j, k, padding):
    """im2col patch for output (i, j), ordered (m, n, c), zero-padded."""
    h, wd, cin = shape3(x)
    patch = []
    for m in range(k):
        for n in range(k):
            iy, ix = i + m - padding, j + n - padding
            if 0 <= iy < h and 0 <= ix < wd:
                patch.extend(x[iy][ix])
            else:
                patch.extend([0] * cin)
    return patch


def cross_check(mode, x, w, y, padding):
    """Recompute y with an im2col dot-product formulation and assert equality."""
    if mode == 'pw':
        ref = standard_conv(x, w, padding)
    else:
        h, wd, cin = shape3(x)
        k = len(w)
        oh, ow = out_size(h, k, padding), out_size(wd, k, padding)
        if mode == 'std':
            cout = len(w[0][0][0])
            cols = [[w[m][n][c][o] for m in range(k) for n in range(k) for c in range(cin)]
                    for o in range(cout)]
        elif mode == 'dw':
            taps = [(m * k + n) * cin for m in range(k) for n in range(k)]
            wdw = [[w[m][n][c] for m in range(k) for n in range(k)] for c in range(cin)]
        else:
            raise ValueError(mode)
        ref = _zeros3(oh, ow, len(y[0][0]))
        for i in range(oh):
            for j in range(ow):
                patch = _patch(x, i, j, k, padding)
                if mode == 'std':
                    ref[i][j] = [sum(map(mul, patch, col)) for col in cols]
                else:
                    ref[i][j] = [sum(patch[t + c] * wv for t, wv in zip(taps, wdw[c])) for c in range(cin)]
    assert ref == y, '%s: cross-check mismatch' % mode
