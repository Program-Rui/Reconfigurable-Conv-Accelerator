Case: pdf_dw
Layer: DW H=5 W=5 Cin=4 Cout=4 pad=0 -> OH=3 OW=3
Data: random, seed 1611658881
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 1 5 5 4 4 0 3 3 36 9
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 9 used, consumption order
golden_out.hex : 36 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (3, 3, Cin) HWC
Pixel tiles 2, channel tiles 1, reduction 72, MACs 324, est. cycles 192
Checks: loop reference == einsum == SRAM-schedule model: PASS
