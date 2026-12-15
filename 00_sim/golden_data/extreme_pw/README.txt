Case: extreme_pw
Layer: PW H=4 W=4 Cin=32 Cout=8 pad=0 -> OH=4 OW=4
Data: extreme, seed 2131707431
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 2 4 4 32 8 0 4 4 128 32
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 32 used, consumption order
golden_out.hex : 128 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (K, K, Cin, Cout) HWIO
Pixel tiles 2, channel tiles 1, reduction 32, MACs 4096, est. cycles 112
Checks: loop reference == einsum == SRAM-schedule model: PASS
