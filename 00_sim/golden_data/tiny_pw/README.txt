Case: tiny_pw
Layer: PW H=1 W=1 Cin=1 Cout=1 pad=0 -> OH=1 OW=1
Data: random, seed 473671434
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 2 1 1 1 1 0 1 1 1 8
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 8 used, consumption order
golden_out.hex : 1 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (K, K, Cin, Cout) HWIO
Pixel tiles 1, channel tiles 1, reduction 8, MACs 1, est. cycles 32
Checks: loop reference == einsum == SRAM-schedule model: PASS
