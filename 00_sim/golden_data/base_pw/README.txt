Case: base_pw
Layer: PW H=8 W=8 Cin=8 Cout=8 pad=0 -> OH=8 OW=8
Data: random, seed 1993947015
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 2 8 8 8 8 0 8 8 512 8
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 8 used, consumption order
golden_out.hex : 512 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (K, K, Cin, Cout) HWIO
Pixel tiles 8, channel tiles 1, reduction 8, MACs 4096, est. cycles 256
Checks: loop reference == einsum == SRAM-schedule model: PASS
