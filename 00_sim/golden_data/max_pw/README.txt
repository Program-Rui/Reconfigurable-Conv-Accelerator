Case: max_pw
Layer: PW H=16 W=16 Cin=32 Cout=32 pad=0 -> OH=16 OW=16
Data: random, seed 164601677
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 2 16 16 32 32 0 16 16 8192 128
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 128 used, consumption order
golden_out.hex : 8192 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (K, K, Cin, Cout) HWIO
Pixel tiles 32, channel tiles 4, reduction 32, MACs 262144, est. cycles 7168
Checks: loop reference == einsum == SRAM-schedule model: PASS
