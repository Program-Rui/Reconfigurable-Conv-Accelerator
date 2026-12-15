Case: odd_ch_pw
Layer: PW H=6 W=6 Cin=12 Cout=13 pad=0 -> OH=6 OW=6
Data: random, seed 367853787
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 2 6 6 12 13 0 6 6 468 32
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 32 used, consumption order
golden_out.hex : 468 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (K, K, Cin, Cout) HWIO
Pixel tiles 5, channel tiles 2, reduction 16, MACs 5616, est. cycles 400
Checks: loop reference == einsum == SRAM-schedule model: PASS
