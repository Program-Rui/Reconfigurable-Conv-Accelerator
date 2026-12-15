Case: narrow_dw
Layer: DW H=3 W=7 Cin=5 Cout=5 pad=1 -> OH=3 OW=7
Data: random, seed 376363133
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 1 3 7 5 5 1 3 7 105 9
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 9 used, consumption order
golden_out.hex : 105 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (3, 3, Cin) HWC
Pixel tiles 3, channel tiles 1, reduction 72, MACs 945, est. cycles 288
Checks: loop reference == einsum == SRAM-schedule model: PASS
