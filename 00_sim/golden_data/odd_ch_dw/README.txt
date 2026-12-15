Case: odd_ch_dw
Layer: DW H=6 W=6 Cin=12 Cout=12 pad=1 -> OH=6 OW=6
Data: random, seed 994301838
config.txt: MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS = 1 6 6 12 12 1 6 6 432 18
ifmap_sram.hex : 1024 x 64-bit words, addr = {cg, y, x}
weight_sram.hex: 1152 x 64-bit words, 18 used, consumption order
golden_out.hex : 432 x 32-bit words, HWC (pixel*Cout + oc)
input_fmap.txt : signed decimal, (H, W, Cin) HWC
weight.txt     : signed decimal, (3, 3, Cin) HWC
Pixel tiles 5, channel tiles 2, reduction 72, MACs 3888, est. cycles 960
Checks: loop reference == einsum == SRAM-schedule model: PASS
