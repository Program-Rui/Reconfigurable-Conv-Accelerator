Case: tiny_dw
Layer: DW H=1 W=1 Cin=3 Cout=3 pad=1 -> OH=1 OW=1
Data: random, seed 848654431
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 1 1 1 3 3 1 1 1 3 9
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 9 used, consumption order
golden_out.hex : 3 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (3, 3, Cin) HWC
Pixel tiles 1, channel tiles 1, reduction 72, MACs 27, est. cycles 96
Checks: loop reference == einsum == SRAM-schedule model: PASS
