Case: max_dw
Layer: DW H=16 W=16 Cin=32 Cout=32 pad=1 -> OH=16 OW=16
Data: random, seed 660686872
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 1 16 16 32 32 1 16 16 8192 36
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 36 used, consumption order
golden_out.hex : 8192 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (3, 3, Cin) HWC
Pixel tiles 32, channel tiles 4, reduction 72, MACs 73728, est. cycles 12288
Checks: loop reference == einsum == SRAM-schedule model: PASS
