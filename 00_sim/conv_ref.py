"""Mathematical convolution references (independent of any hardware schedule).

Layouts: input/output HWC, standard/pointwise weights HWIO, depthwise weights HWC.
All arithmetic is done in int64; no bias, activation or quantization.
"""
import numpy as np


def out_size(size, kernel, stride=1, padding=0):
    return (size + 2 * padding - kernel) // stride + 1


def standard_conv(x, w, stride=1, padding=0):
    """Loop reference: y[i,j,o] = sum_{m,n,c} x[i+m, j+n, c] * w[m,n,c,o]."""
    h, wd, cin = x.shape
    kh, kw, wc, cout = w.shape
    assert cin == wc
    oh = out_size(h, kh, stride, padding)
    ow = out_size(wd, kw, stride, padding)
    assert oh > 0 and ow > 0
    xp = np.pad(x.astype(np.int64), ((padding, padding), (padding, padding), (0, 0)))
    w = w.astype(np.int64)
    y = np.zeros((oh, ow, cout), dtype=np.int64)
    for i in range(oh):
        for j in range(ow):
            for m in range(kh):
                for n in range(kw):
                    # Vector over (c, o) keeps the loop reference fast enough.
                    y[i, j, :] += xp[i * stride + m, j * stride + n, :] @ w[m, n, :, :]
    return y


def depthwise_conv(x, w, stride=1, padding=0):
    """Loop reference (depth multiplier 1): y[i,j,c] = sum_{m,n} x[i+m, j+n, c] * w[m,n,c]."""
    h, wd, cin = x.shape
    kh, kw, wc = w.shape
    assert cin == wc
    oh = out_size(h, kh, stride, padding)
    ow = out_size(wd, kw, stride, padding)
    assert oh > 0 and ow > 0
    xp = np.pad(x.astype(np.int64), ((padding, padding), (padding, padding), (0, 0)))
    w = w.astype(np.int64)
    y = np.zeros((oh, ow, cin), dtype=np.int64)
    for i in range(oh):
        for j in range(ow):
            for m in range(kh):
                for n in range(kw):
                    y[i, j, :] += xp[i * stride + m, j * stride + n, :] * w[m, n, :]
    return y


def pointwise_conv(x, w, stride=1, padding=0):
    """1x1 convolution as a matrix product over the channel axis."""
    assert w.shape[:2] == (1, 1) and x.shape[2] == w.shape[2]
    xp = np.pad(x.astype(np.int64), ((padding, padding), (padding, padding), (0, 0)))
    xp = xp[::stride, ::stride, :]
    h, wd, cin = xp.shape
    cout = w.shape[3]
    return (xp.reshape(-1, cin) @ w.reshape(cin, cout).astype(np.int64)).reshape(h, wd, cout)


def _windows(x, kernel, stride, padding):
    """Sliding windows of shape (oh, ow, c, m, n); built by slicing so it works on old NumPy."""
    xp = np.pad(x.astype(np.int64), ((padding, padding), (padding, padding), (0, 0)))
    h, w, c = x.shape
    oh = out_size(h, kernel, stride, padding)
    ow = out_size(w, kernel, stride, padding)
    win = np.zeros((oh, ow, c, kernel, kernel), dtype=np.int64)
    for m in range(kernel):
        for n in range(kernel):
            win[:, :, :, m, n] = xp[m:m + stride * oh:stride, n:n + stride * ow:stride, :]
    return win


def cross_check(mode, x, w, y, stride=1, padding=0):
    """Recompute y with an einsum formulation and assert equality."""
    if mode == 'std':
        ref = np.einsum('ijcmn,mnco->ijo', _windows(x, w.shape[0], stride, padding), w.astype(np.int64))
    elif mode == 'dw':
        ref = np.einsum('ijcmn,mnc->ijc', _windows(x, w.shape[0], stride, padding), w.astype(np.int64))
    elif mode == 'pw':
        ref = standard_conv(x, w, stride, padding)
    else:
        raise ValueError(mode)
    np.testing.assert_array_equal(y, ref)


def reference(mode, x, w, padding):
    if mode == 'std':
        return standard_conv(x, w, 1, padding)
    if mode == 'dw':
        return depthwise_conv(x, w, 1, padding)
    if mode == 'pw':
        return pointwise_conv(x, w, 1, padding)
    raise ValueError(mode)
