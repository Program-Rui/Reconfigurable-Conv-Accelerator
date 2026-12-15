Case: narrow_pw
Layer: PW H=3 W=7 Cin=5 Cout=3 pad=0 -> OH=3 OW=7
Data: random, seed 952110888
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 2 3 7 5 3 0 3 7 63 8
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 8 used, consumption order
golden_out.hex : 63 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (K, K, Cin, Cout) HWIO
Pixel tiles 3, channel tiles 1, reduction 8, MACs 315, est. cycles 96
Checks: loop reference == einsum == SRAM-schedule model: PASS
