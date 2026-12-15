Case: pdf_std
Layer: STD H=5 W=5 Cin=4 Cout=8 pad=0 -> OH=3 OW=3
Data: random, seed 809898170
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 0 5 5 4 8 0 3 3 72 72
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 72 used, consumption order
golden_out.hex : 72 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (K, K, Cin, Cout) HWIO
Pixel tiles 2, channel tiles 1, reduction 72, MACs 2592, est. cycles 192
Checks: loop reference == einsum == SRAM-schedule model: PASS
