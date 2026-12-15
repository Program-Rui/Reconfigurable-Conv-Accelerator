Case: odd_ch_std
Layer: STD H=6 W=6 Cin=12 Cout=13 pad=1 -> OH=6 OW=6
Data: random, seed 547504394
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 0 6 6 12 13 1 6 6 468 288
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 288 used, consumption order
golden_out.hex : 468 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (K, K, Cin, Cout) HWIO
Pixel tiles 5, channel tiles 2, reduction 144, MACs 50544, est. cycles 1680
Checks: loop reference == einsum == SRAM-schedule model: PASS
