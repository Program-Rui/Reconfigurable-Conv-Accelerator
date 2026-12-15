Case: base_std
Layer: STD H=8 W=8 Cin=8 Cout=8 pad=1 -> OH=8 OW=8
Data: random, seed 1109158114
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 0 8 8 8 8 1 8 8 512 72
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 72 used, consumption order
golden_out.hex : 512 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (K, K, Cin, Cout) HWIO
Pixel tiles 8, channel tiles 1, reduction 72, MACs 36864, est. cycles 768
Checks: loop reference == einsum == SRAM-schedule model: PASS
