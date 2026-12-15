Case: narrow_std
Layer: STD H=3 W=7 Cin=5 Cout=3 pad=1 -> OH=3 OW=7
Data: random, seed 71028643
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 0 3 7 5 3 1 3 7 63 72
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 72 used, consumption order
golden_out.hex : 63 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (K, K, Cin, Cout) HWIO
Pixel tiles 3, channel tiles 1, reduction 72, MACs 2835, est. cycles 288
Checks: loop reference == einsum == SRAM-schedule model: PASS
