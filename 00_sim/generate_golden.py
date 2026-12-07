"""Generate signed convolution test vectors for an RTL testbench.
Requires NumPy. Edit Parameter Settings, then run python generate_golden.py.
Optional command-line arguments override settings. Hex: one two's-complement
word per line, C-order (last index fastest). No bias or quantization.
"""
import argparse
from pathlib import Path
import numpy as np

# ============================================================
# Parameter Settings
# ============================================================
# Feature Map
M = 8
N = 8
CIN = 8
COUT = 8

# Convolution
K = 3
STRIDE = 1
PADDING = 1
POINTWISE_PADDING = 0

# Fixed design assumptions: signed INT8 input/weight, signed INT32 output.
# Depth Multiplier = 1; Pointwise Kernel Size = 1.

# Random Settings (inclusive bounds)
INPUT_MIN = -128
INPUT_MAX = 127
WEIGHT_MIN = -8
WEIGHT_MAX = 7
SEED = 42

# Output Settings
OUT_DIR = 'golden_data'


def standard_conv(x, w, stride=1, padding=0):
    h, n, cin = x.shape
    kh, kw, wc, cout = w.shape
    assert cin == wc
    oh = (h + 2*padding - kh)//stride + 1
    ow = (n + 2*padding - kw)//stride + 1
    assert oh > 0 and ow > 0
    x = np.pad(x.astype(np.int64), ((padding,padding),(padding,padding),(0,0)))
    w = w.astype(np.int64)
    y = np.zeros((oh, ow, cout), dtype=np.int64)
    for i in range(oh):
        for j in range(ow):
            for o in range(cout):
                for m in range(kh):
                    for n in range(kw):
                        for c in range(cin):
                            y[i,j,o] += x[i*stride+m,j*stride+n,c] * w[m,n,c,o]
    return y


def depthwise_conv(x, w, stride=1, padding=0):
    h, n, cin = x.shape
    kh, kw, wc = w.shape  # Depth Multiplier = 1
    assert cin == wc
    oh = (h + 2*padding - kh)//stride + 1
    ow = (n + 2*padding - kw)//stride + 1
    assert oh > 0 and ow > 0
    x = np.pad(x.astype(np.int64), ((padding,padding),(padding,padding),(0,0)))
    w = w.astype(np.int64)
    y = np.zeros((oh, ow, cin), dtype=np.int64)
    for i in range(oh):
        for j in range(ow):
            for c in range(cin):
                for m in range(kh):
                    for n in range(kw):
                        y[i,j,c] += x[i*stride+m,j*stride+n,c] * w[m,n,c]
    return y


def pointwise_conv(x, w, stride=1, padding=0):
    assert w.shape[:2] == (1,1) and x.shape[2] == w.shape[2]
    x = np.pad(x.astype(np.int64), ((padding,padding),(padding,padding),(0,0)))
    x = x[::stride, ::stride, :]
    h, n, cin = x.shape
    cout = w.shape[3]
    return (x.reshape(-1,cin) @ w.reshape(cin,cout).astype(np.int64)).reshape(h,n,cout)


def save_data(path, data, bits):
    values = data.ravel(order='C')
    lo, hi = -(1 << (bits-1)), (1 << (bits-1))-1
    if np.any(values < lo) or np.any(values > hi):
        raise OverflowError(f'{path.name}: exceeds signed {bits}-bit range')
    mask = (1 << bits)-1
    digits = (bits+3)//4
    path.with_suffix('.hex').write_text(''.join(f'{int(v)&mask:0{digits}X}\n' for v in values))
    path.with_suffix('.txt').write_text(''.join(f'{int(v)}\n' for v in values))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for name, default in [('height',M),('width',N),('cin',CIN),('cout',COUT),
                          ('kernel',K),('stride',STRIDE),('padding',PADDING),
                          ('pointwise-padding',POINTWISE_PADDING),
                          ('input-min',INPUT_MIN),('input-max',INPUT_MAX),
                          ('weight-min',WEIGHT_MIN),('weight-max',WEIGHT_MAX),('seed',SEED)]:
        p.add_argument('--'+name,type=int,default=default)
    p.add_argument('--out',default=OUT_DIR)
    a = p.parse_args()
    if a.seed < 0:
        p.error('Seed must be nonnegative.')
    if min(a.height,a.width,a.cin,a.cout,a.kernel,a.stride) <= 0 or min(a.padding,a.pointwise_padding) < 0:
        p.error('Dimensions and stride must be positive; padding must be nonnegative.')
    if min(a.height,a.width)+2*a.padding < a.kernel:
        p.error('Padded input must be at least as large as kernel.')
    if not -128 <= a.input_min <= a.input_max <= 127:
        p.error('Input range must fit signed 8-bit and min <= max.')
    if not -128 <= a.weight_min <= a.weight_max <= 127:
        p.error('Weight range must fit signed 8-bit and min <= max.')
    # Conservative guard against overflow in the int64 reference accumulator.
    bound = max(abs(a.input_min),abs(a.input_max))*max(abs(a.weight_min),abs(a.weight_max))*a.kernel**2*a.cin
    if bound > np.iinfo(np.int64).max:
        p.error('Worst-case accumulation exceeds int64 reference range.')
    out = Path(a.out)
    rng = np.random.default_rng(a.seed)
    x = rng.integers(a.input_min,a.input_max+1,size=(a.height,a.width,a.cin),dtype=np.int64)
    def rand_weight(shape):
        return rng.integers(a.weight_min,a.weight_max+1,size=shape,dtype=np.int64)
    ws = rand_weight((a.kernel,a.kernel,a.cin,a.cout))
    wd = rand_weight((a.kernel,a.kernel,a.cin))
    wp = rand_weight((1,1,a.cin,a.cout))
    ys = standard_conv(x,ws,a.stride,a.padding)
    yd = depthwise_conv(x,wd,a.stride,a.padding)
    yp = pointwise_conv(x,wp,a.stride,a.pointwise_padding)
    # Independent cross-checks.
    xp = np.pad(x,((a.padding,a.padding),(a.padding,a.padding),(0,0)))
    windows = np.lib.stride_tricks.sliding_window_view(xp,(a.kernel,a.kernel),axis=(0,1))[::a.stride,::a.stride]
    np.testing.assert_array_equal(ys,np.einsum('ijcmn,mnco->ijo',windows,ws))
    np.testing.assert_array_equal(yd,np.einsum('ijcmn,mnc->ijc',windows,wd))
    np.testing.assert_array_equal(yp,standard_conv(x,wp,a.stride,a.pointwise_padding))
    items = [('input_fmap',x,8),('standard_weight',ws,8),
             ('standard_golden',ys,32),('depthwise_weight',wd,8),
             ('depthwise_golden',yd,32),('pointwise_weight',wp,8),
             ('pointwise_golden',yp,32)]
    # Fail before writing any new files if the requested output width is too small.
    for name,data,bits in items:
        if np.any(data < -(1<<(bits-1))) or np.any(data > (1<<(bits-1))-1):
            raise OverflowError(f'{name}: exceeds signed {bits}-bit range')
    out.mkdir(parents=True,exist_ok=True)
    lines = [f'Seed: {a.seed}',f'Stride: {a.stride}',
             f'Standard/Depthwise padding: {a.padding}',f'Pointwise padding: {a.pointwise_padding}',
             f'Input range: [{a.input_min}, {a.input_max}]',f'Weight range: [{a.weight_min}, {a.weight_max}]',
             'Depth Multiplier: 1', 'Bias: none; activation: none; quantization: none',
             'Hex: one two\'s-complement word per line; txt: signed decimal.',
             'Input/output layout HWC; standard/pointwise weights HWIO; depthwise weights HWC.',
             'Independent reference cross-check: PASS','']
    for name,data,bits in items:
        save_data(out/name,data,bits)
        line = f'{name}: shape={data.shape}, words={data.size}, signed bits={bits}'
        print(line)
        lines.append(line)
    (out/'README.txt').write_text('\n'.join(lines)+'\n')

if __name__ == '__main__':
    main()