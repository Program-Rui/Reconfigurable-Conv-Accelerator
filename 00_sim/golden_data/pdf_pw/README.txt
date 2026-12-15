Case: pdf_pw
Layer: PW H=5 W=5 Cin=4 Cout=8 pad=0 -> OH=5 OW=5
Data: random, seed 1319182804
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 2 5 5 4 8 0 5 5 200 8
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 8 used, consumption order
golden_out.hex : 200 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (K, K, Cin, Cout) HWIO
Pixel tiles 4, channel tiles 1, reduction 8, MACs 800, est. cycles 128
Checks: loop reference == einsum == SRAM-schedule model: PASS
