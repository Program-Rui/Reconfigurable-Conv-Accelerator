# Reconfigurable Convolution Accelerator — 架構規劃文件

> 狀態：**已接受**（2026-12-15）
> 規格來源：`background.pdf`
> 本文件確定後才開始 RTL 實作；任何變更需先更新本文件並經使用者同意。

---

## 0. 規格與已確認決策

### 0.1 規格（`background.pdf` §2）
| 項目 | 規格 |
|---|---|
| 卷積模式 | Standard、Depthwise（Depth Multiplier = 1）、Pointwise |
| Dataflow | Output Stationary (OS) |
| PE Array | 8×8 |
| Kernel | 1×1（PW）、3×3（STD / DW） |
| Stride | 1 |
| Padding | 0、1（Zero Padding） |
| 資料寬度 | Input INT8、Weight INT8、Accumulator INT32、Output INT32 |
| Peak Throughput | 64 MACs/cycle |
| 不含 | Bias、Activation、Re-quantization；Group / Dilated Conv（列為未來工作） |

### 0.2 使用者已確認的設計決策
| 項目 | 決策 |
|---|---|
| Depthwise 映射 | 先做 **方案 A（遮罩式）**，驗證後另開優化階段做 **方案 B（DW 專用資料流）** |
| 頂層介面 | 內建輸入 buffer + Host 寫入埠 + config 暫存器，start 後自主完成整層 |
| 輸入 buffer | **SRAM macro**（ifmap、weight 各一顆單埠 SRAM） |
| 實作目標 | DC 合成 + APR，製程 **ADFP TSMC 16nm**；**最小面積、最高頻率** |
| PE | **單級**（乘法與累加同一 cycle） |
| 輸出 | **串流輸出**，不放 ofmap SRAM |
| 最大層尺寸 | H, W ≤ 16；Cin, Cout ≤ 32 |
| 驗證環境 | 使用者於工作站跑 VCS，以截圖回報；本機僅執行 Python golden model |

---

## 1. 頂層架構

```
                 +-----------------------------------------------------------------+
 host_ifmap_* -->| IFMAP SRAM  (1-port, 64b x 1024)                                |
                 |      | Q (64b)                                                  |
                 |      v                                                          |
                 |  ifmap_feeder : round-robin addr gen + 8 row word regs (64b)    |
                 |      | 8 x INT8 + 8 x first  (left edge, skew built-in)         |
                 |      v                                                          |
 host_weight_* ->| WEIGHT SRAM (1-port, 64b x 1152)                                |
                 |      | Q (64b)                                                  |
                 |      v                                                          |
                 |  weight_feeder : step counter addr + DW one-hot mask + skew     |
                 |      | 8 x INT8 (top edge)                                      |
                 |      v                                                          |
 cfg_* / start ->|  conv_ctrl (tile loops, FSM)  --ctrl-->  pe_array (8x8 OS)      |
 busy / done  <--|                                              | drain (bottom)   |
                 +----------------------------------------------|------------------+
                                                                v
                                          out_valid / out_data[255:0] / out_pixel / ...
```

### 1.1 模組清單
| 模組 | 檔案 | 說明 |
|---|---|---|
| `conv_acc_core` | `01_rtl/rtl/conv_acc_core.v` | core（晶片的 level 1；P6 前名為 `conv_acc_top`），連接 SRAM、feeder、陣列、控制器，32-bit 輸出串流 |
| `conv_ctrl` | `01_rtl/rtl/conv_ctrl.v` | config 鎖存、tile 迴圈、FSM、節奏化 drain / 輸出控制 |
| `ifmap_feeder` | `01_rtl/rtl/ifmap_feeder.v` | ifmap 位址產生、zero padding、row word 暫存器 |
| `weight_feeder` | `01_rtl/rtl/weight_feeder.v` | weight 位址計數、DW 遮罩、column skew |
| `pe_array` | `01_rtl/rtl/pe_array.v` | 8×8 PE 網格（參數化 N） |
| `pe` | `01_rtl/rtl/pe.v` | 單級 MAC PE（取代 HW2 版本） |
| `sram_sp_wrapper` | `01_rtl/rtl/sram_sp_wrapper.v` | 單埠 SRAM wrapper（多顆 macro 拼接，§9.1） |
| `sram_sp_macro` | `01_rtl/rtl/sram_sp_macro.v` | 單顆 macro（`ADFP_SRAM` 時為 TS1N macro，否則為行為模型） |
| `sram_sp_model` | `01_rtl/sim_model/sram_sp_model.v` | SRAM 行為模型（僅模擬） |

HW2 遺留檔（`pe.v`、`SA.v`、`tb_pe_sa.sv`）於 P2 移至 `01_rtl/legacy/`，不再編譯（避免與新 `pe` 同名衝突），保留作參考。

---

## 2. 統一運算映射（OS）

### 2.1 卷積 → 矩陣乘法
三種卷積都可視為「輸出 pixel × 輸出 channel × 歸約維度」：

| 模式 | 輸出 pixel 數 P | 輸出 channel | 歸約維度 |
|---|---|---|---|
| Standard | OH·OW | Cout | (m, n, c)，長度 K²·Cin |
| Pointwise | H·W | Cout | c，長度 Cin |
| Depthwise | OH·OW | Cin | (m, n)，長度 K²（各 channel 獨立） |

其中 OH = H + 2·pad − K + 1、OW = W + 2·pad − K + 1（stride = 1）。

### 2.2 陣列映射
- **Row r（0..7）** = tile 內第 r 個輸出 pixel，p = 8·pt + r，pixel 以 `oy·OW + ox` 扁平化編號，**可跨輸出列**（OW < 8 時不浪費 row）。p ≥ P 的 row 餵 0（padding slot）。
- **Column c（0..7）** = tile 內第 c 個輸出 channel，oc = 8·cot + c；oc ≥ Cout 的 column 權重為 0。
- **時間** = 歸約步 s。PE(r, c) 在 cycle `s + r + c`（相對於 tile 起點）處理第 s 步。

### 2.3 歸約迴圈順序（所有模式共用）
```
for cg   in 0 .. CG-1        // input-channel group of 8, CG = ceil(Cin / 8)
  for m  in 0 .. K-1
    for n in 0 .. K-1
      for c_lo in 0 .. 7     // channel inside the group (innermost)
        s = ((cg*K + m)*K + n)*8 + c_lo
```
- **channel 最內層、組大小固定 8**：這是 ifmap SRAM round-robin 無衝突的前提（§4）。
- Cin 不是 8 的倍數時，最後一組多出的 channel 以 0 補齊（由 feeder 遮罩，§4.5）。
- 每 8 個 step 構成一個 **macro-step** k = (cg, m, n)。

| 模式 | 歸約長度 RED | 說明 |
|---|---|---|
| PW | 8·CG | K = 1 |
| STD | 9·8·CG | K = 3 |
| DW（方案 A） | 9·8 | 每個 channel tile 只歸約自己那一組 cg |

### 2.4 Tile 迴圈
- STD / PW：`for pt in 0..PT-1, for cot in 0..COT-1`，PT = ceil(P/8)、COT = ceil(Cout/8)。
- DW：`for pt in 0..PT-1, for cg in 0..CG-1`（輸出 channel tile = 輸入 channel group）。

### 2.5 Depthwise 方案 A（遮罩式）
- DW 等價於權重為 block-diagonal 的 Standard conv：
  `W'(m, n, cin, oc) = (cin == oc) ? W_dw(m, n, oc) : 0`，在 8-channel 組內計算。
- 歸約步 s = (m, n, c_lo) 時，column j 只有在 `c_lo == j` 時拿到 `W_dw(m, n, 8·cg + j)`，其餘為 0。
- ifmap 路徑與 STD **完全相同**；PE 與陣列**不需為 DW 修改**。
- 代價：DW 利用率約 1/8。方案 B（§10）為後續優化。

---

## 3. PE 與 PE Array

### 3.1 PE（單級 MAC）
| Port | 方向 | 寬度 | 說明 |
|---|---|---|---|
| `clk`, `rst_n` | in | 1 | |
| `ifmap_in` / `ifmap_out` | in / out | 8（signed） | 由左往右傳 |
| `first_in` / `first_out` | in / out | 1 | tile 起始標記，與 ifmap 同步往右傳 |
| `weight_in` / `weight_out` | in / out | 8（signed） | 由上往下傳 |
| `drain` | in | 1 | 排空模式 |
| `acc_in` | in | 32 | 來自上方 PE 的 acc（drain 用；row 0 接 0） |
| `acc_out` | out | 32（signed） | 本 PE 的 acc |

行為（每個 posedge）：
```
ifmap_out  <= ifmap_in;          // always shift, no enable
first_out  <= first_in;
weight_out <= weight_in;
if (drain)         acc <= acc_in;              // shift down toward bottom edge
else if (first_in) acc <= ifmap_in * weight_in; // start new output
else               acc <= acc + ifmap_in * weight_in;
```
- 乘法 8b × 8b signed → 16b，sign-extend 至 32b，32b 累加（wrap-around；規格範圍內最大 |sum| = 128·128·9·32 ≈ 4.7M < 2³¹，不會溢位）。
- **面積 / 頻率設計重點**：
  - 資料暫存器無 enable：tile 之間串流 0，不需 enable mux，也沒有 64 個 PE 的全域 enable 扇出。
  - `first` 隨資料 systolic 傳遞，取代全域 clear：無全域 clear 扇出，也不需要額外的清除 cycle。
  - 重置：`ifmap_out`、`first_out`、`weight_out` 帶非同步重置；`acc` 不重置（由 `first` 覆寫），可省面積。
- 每 PE 暫存器：8 + 1 + 8 + 32 = 49 flops。
- 預期 critical path：8×8 乘法 + 32b 加法 + 3:1 mux。

### 3.2 PE Array
- 參數 `N = 8`、`DATA_WIDTH = 8`、`ACC_WIDTH = 32`，以 generate 建構 N×N。
- 左緣輸入：`ifmap_left[N*8-1:0]`、`first_left[N-1:0]`。
- 上緣輸入：`weight_top[N*8-1:0]`。
- 底緣輸出：`acc_bottom[N*32-1:0]`（row N−1 的 acc，drain 時依序輸出各 row）。
- `drain` 為全域訊號（每 tile 只切換一次；合成可複製 buffer）。

---

## 4. IFMAP SRAM 與 `ifmap_feeder`

### 4.1 SRAM 組織
- 單埠 SRAM，**word = 64 bits = 同一 pixel、同一 channel group 的 8 個 INT8 channel**（byte i = channel 8·cg + i，little-endian byte order）。
- 位址 = `{cg[1:0], y[3:0], x[3:0]}`，深度 4 × 16 × 16 = **1024**，容量 8 KB。
- 純 bit 拼接，**無乘法**；小於最大尺寸的層只是不用到部分位址。

### 4.2 Round-robin 讀取（無衝突）
- 每個 row 在一個 macro-step 內連續消耗 8 個 channel → 每 8 cycle 才需要一個新 word。
- Row r 的資料天生比 row r−1 晚 1 cycle（skew）→ 8 個 row 的取用時間互相錯開。
- 因此 **cycle t 只服務 row (t mod 8)**，單埠 SRAM 每 cycle 剛好讀 1 次，**永遠不衝突**，也不需要複製 buffer。

### 4.3 Row word 暫存器（skew 自然產生）
- 每 row 一個 64b 暫存器（共 8 × 64 = 512 flops）。
- 載入新 word 後，每 cycle 右移 8 bits，低位 byte 送到陣列左緣 → row r 的 channel 串流自然延遲 r cycle，**不需額外 skew delay line**。
- 同時輸出 `first`：row r 在 macro-step 0、c_lo = 0 那個 cycle 拉高。

### 4.4 共享位址產生器
- 單一組位址邏輯，以 round-robin 時分多工服務 8 個 row。
- 每 row 保存輸出座標 `(oy_r, ox_r)`（8 × 8 bits）與 `valid_r`（p < P）。
- 輸入座標：`iy = oy_r + m − pad`、`ix = ox_r + n − pad`。
- 越界（`iy ∉ [0, H)` 或 `ix ∉ [0, W)`，即 zero padding）或 `!valid_r` → **不啟動 SRAM**（`CEB = 1`，省功耗），row 載入 0。
- **Row 座標求法（無除法器）**：每個 tile 的第一輪 round-robin 中，row r 的座標由 row r−1 的座標 +1 得到（`ox + 1 == OW` 時換列）；row 0 接續上一個 tile 的 row 7。座標存起來後，後續 macro-step 重複使用。

### 4.5 Channel 遮罩
- SRAM Q 與 row 暫存器之間有一個**共享** byte mask：最後一組 cg 中 `8·cg + i ≥ Cin` 的 byte 清為 0。
- 保證 SRAM 中未初始化的值（模擬時為 X）不會進入陣列。

### 4.6 時序（P3 實作並以 `tb_ifmap_feeder` 驗證）
- T0 = `tile_start` 為 high 的 cycle；u = 8k + r 為發出序號（macro-step k、row r）。
- Pipeline：
  - A（cycle T0+1+u）：計算 row r 的座標、zero-padding 判斷與 SRAM 位址。
  - B（T0+2+u）：位址 / CEB 暫存器驅動 SRAM。
  - C（T0+3+u）：SRAM Q 經 channel 遮罩後載入 row r 的 word 暫存器。
  - T0+4+u 起由 row 暫存器逐 byte 送出。
- 因此 **row r 於 cycle `T0 + 4 + s + r` 送出第 s 步**（`first` 與第 0 步同時）。
- `issue_valid` 於 T0+1 .. T0+RED 為 high，`issue_last` 於 T0+RED；下一個 `tile_start` 最早可在 `issue_last` 同一個 cycle（tile 之間無空檔）。
- 與原規劃的差異：SRAM 位址多一級暫存器（A → B），讓座標加法 / 邊界比較不和 SRAM setup 串在同一條路徑上，換取頻率；代價約 11 flops、延遲多 1 cycle。
- Row 座標存在 8 筆旋轉 shift register（head = 正在發出的 row）。新 pixel tile 的 row 座標 = 前一個 row 的座標 +1（換列時 wrap），`layer_start` 時從 pixel 0 開始，不需要另存「下一個 pixel」座標。

---

## 5. WEIGHT SRAM 與 `weight_feeder`

### 5.1 SRAM 組織（layout contract，由 Python generator 產生）
- 單埠 SRAM，**word = 64 bits**，深度 **1152**（= 4 cot × 9 taps × 32 channels），容量 9 KB。

| 模式 | word 內容（byte j） | word 順序（位址遞增） | 該層使用 word 數 |
|---|---|---|---|
| STD | `W(m, n, cin, oc = 8·cot + j)` | `cot → cg → m → n → c_lo`（與 §2.3 消耗順序一致） | COT · 9 · 8·CG |
| PW | `W(0, 0, cin, oc = 8·cot + j)` | `cot → cg → c_lo` | COT · 8·CG |
| DW | `W_dw(m, n, c = 8·cg + j)` | `cg → m → n` | CG · 9 |

- 超出 Cin / Cout 的位置一律填 0（由 generator 保證）。
- 因為 tile 迴圈是 pixel tile 在外、channel tile 在內，同一個 pixel tile 內各 tile 使用的 weight word 是連續的：位址就是一個計數器，**新的 pixel tile 歸零，否則接續上一個 tile** → 只需一個 11-bit 計數器，無乘法、無 tile_base 加法。

### 5.2 讀取方式
- STD / PW：每個歸約步讀 1 個 word（每 cycle 1 次）。
- DW：同一 macro-step 的 8 個 cycle 重複讀同一個位址（不加 64b 保持暫存器，以省面積），再以 one-hot mask 只保留 byte `c_lo`。

### 5.3 Column skew 與時序（P3 實作並以 `tb_weight_feeder` 驗證）
- SRAM Q 經遮罩（DW one-hot、閒置時清 0）後先進入一級 64b 暫存器（column 0 的輸出），column c 再加 c 級延遲 → 8 + 28 = 36 bytes = **288 flops**。
- 時序：`step_valid` 接 `ifmap_feeder.issue_valid`（T0+1 .. T0+RED）。第 j 步於 T0+1+j 發出，位址暫存器於 T0+2+j 驅動 SRAM，Q 於 T0+3+j 有效，**column c 於 `T0 + 4 + j + c` 進入陣列上緣**；ifmap row r 於 `T0 + 4 + j + r` 進入左緣 → 在 PE(r, c) 於 `T0 + 4 + j + r + c` 相遇。
- 與原規劃的差異：原規劃 column 0 直接取 SRAM Q（224 flops），但這樣「SRAM 讀取時間 + 8×8 乘法 + 32b 加法」會串成同一條路徑而成為 critical path；改成先暫存一級，多 64 flops、延遲多 1 cycle。

---

## 6. Drain 與輸出串流

### 6.1 Drain
- 最後一步 s = RED − 1 於 cycle `T0 + 4 + RED − 1 + 14 = T0 + RED + 17` 到達 PE(7, 7)（§4.6、§5.3 的時序）；`drain` 於 T0 + RED + 18 .. T0 + RED + 25 拉高 8 個 cycle（P4 實作）。
- Drain 時 acc 往下移，底列（row 7）每 cycle 輸出一個 row：第 d 個 drain cycle 輸出原 row `7 − d`，也就是 pixel `8·pt + 7 − d`。
- 選擇「往下」drain 的原因：row r 在 drain 第 r cycle 後就不再被使用，後續的 tile overlap 優化（§10）可以直接在這個基礎上進行。

### 6.2 輸出介面（P6 起：32-bit 串流，方案 A；無 backpressure）
| Port | 寬度 | 說明 |
|---|---|---|
| `out_valid` | 1 | 本 cycle 的 `out_data` 是一個輸出值 |
| `out_data` | 32 | 一個 INT32 結果（bottom row 的 8 選 1，打一級暫存器） |
| `out_last` | 1 | 整層最後一個輸出；`done` 在同一個 cycle |

- 順序固定（`docs/chip_io_plan.md` §4.3）：`pt` → channel tile → pixel 8·pt+7 到 8·pt（只送 < OH·OW 的）→ lane 0..L−1。接收端依 config 自行換算 HWC 位址。
- P4 的 256-bit 介面（`out_pixel`、`out_oc_base`、`out_lane_mask`）已移除。

---

## 7. 控制器與 Host 介面

### 7.1 Config（`start` 時鎖存）
| Port | 寬度 | 範圍 / 編碼 |
|---|---|---|
| `cfg_mode` | 2 | 0 = STD、1 = DW、2 = PW |
| `cfg_h`, `cfg_w` | 5 | 1..16 |
| `cfg_cin`, `cfg_cout` | 6 | 1..32（DW 忽略 `cfg_cout`） |
| `cfg_pad` | 1 | 0 / 1（PW 必須為 0） |

- K 由 mode 推得（PW → 1，其他 → 3）。
- 非法組合（例如 H + 2·pad < K）由 Host 負責避免，不加硬體檢查（省面積）；testbench 會 assert。

### 7.2 Host SRAM 寫入埠（僅 `busy == 0` 時有效）
| Port | 寬度 |
|---|---|
| `host_ifmap_we`, `host_ifmap_addr`, `host_ifmap_wdata` | 1, 10, 64 |
| `host_weight_we`, `host_weight_addr`, `host_weight_wdata` | 1, 11, 64 |

- 與引擎共用 SRAM 單埠，以 mux 切換；`busy` 時忽略 Host 寫入。

### 7.3 控制埠
- `start`（idle 時的 1-cycle pulse）、`busy`、`done`（整層完成的 1-cycle pulse）。

### 7.4 FSM（P4 實作，P6 改為節奏化 drain：`conv_ctrl`）
```
IDLE --start--> FEED --(issue_last)--> POST (pc = 1 .. 17) --> DRAIN (row 0..7, lane 0..L-1) --+--> FEED (next tile)
                                                                                              +--> IDLE + done (last tile)
```
> P6 起：pc 17 之後進入 DRAIN，每列有效 pixel 逐 lane 送出（每 cycle 一個 INT32），送最後一個 lane 時 drain；無效列只花 1 cycle。最後一次 drain 的下一個 cycle 發出下一個 tile 的 `tile_start` 或 `done`。每個 tile **RED + 18 + N_drain** cycles，整層 **Σ + 1**（`docs/chip_io_plan.md` §4.2）。以下為 P4 的原始描述。
- `start`（IDLE 時）鎖存 config 並算出 feeder 需要的靜態值（OH、OW、CG−1、channel 遮罩等），同一個 cycle 發出第一個 `tile_start`（含 `layer_start`）。
- FEED：歸約步由 feeder 自行排序；控制器只等 `issue_last`（T0 + RED）。
- POST：`pc` = issue_last 之後的 cycle 數。
  - pc 18..25：`drain`，同時輸出 8 筆 beat（row 7 先出）。
  - pc 22：下一個 tile 的 `tile_start`；它的第 0 步在 pc 26 才到 PE(0, 0)，剛好在 drain 之後（已用 Python 逐 cycle 模型確認再早 1 cycle 就會出錯）。
  - pc 25：最後一個 tile → 下一個 cycle `done`、`busy` 降低；否則更新 `pt / ot` 回到 FEED。
- 每個 tile 需要 **RED + 22** cycles；整層從 `start` 到 `done` 為 **tiles · (RED + 22) + 5** cycles（top testbench 逐 case 檢查這個數字）。
- 計數器只有 `pc`（5 bit）、`pt`（5 bit）、`ot`（2 bit）。輸出 pixel 是否有效需要 P = OH · OW：在 `start` 之後以一個 5 × 5 bit 乘法算一次並暫存（只用在 drain 判斷，不在任何位址路徑上）。
- `done` 的同一個 cycle 即可再送 `start`（back-to-back）。

---

## 8. 效能

### 8.1 P6（方案 A：32-bit 串流，tile = RED + 18 + N_drain，整層 + 1）
| 測例 | 總 cycles | MACs | MACs/cycle | 利用率 |
|---|---|---|---|---|
| PDF STD 5×5×4→8, pad 0 | 260 | 2592 | 10.0 | 16% |
| PDF DW 5×5×4, pad 0 | 224 | 324 | 1.4 | 2% |
| PDF PW 5×5×4→8 | 312 | 800 | 2.6 | 4% |
| STD 8×8×8→8, pad 1 | 1233 | 36864 | 29.9 | 47% |
| STD 16×16×32→32, pad 1 | 47361 | 2359296 | 49.8 | 78% |
| DW 16×16×32, pad 1 | 19713 | 73728 | 3.7 | 6% |
| PW 16×16×32→32 | 14593 | 262144 | 18.0 | 28% |

- 32 根輸出腳每 cycle 一個 INT32，DW / PW 主要受輸出頻寬限制（`docs/chip_io_plan.md` §4.4）。

### 8.2 P4（256-bit 輸出，tile = RED + 22 cycles，整層 + 5）

| 測例 | tiles | RED | 總 cycles | MACs | MACs/cycle | 利用率 |
|---|---|---|---|---|---|---|
| PDF STD 5×5×4→8, pad 0 | 2 | 72 | 193 | 2592 | 13.4 | 21% |
| PDF DW 5×5×4, pad 0 | 2 | 72 | 193 | 324 | 1.7 | 3% |
| PDF PW 5×5×4→8 | 4 | 8 | 125 | 800 | 6.4 | 10% |
| STD 8×8×8→8, pad 1 | 8 | 72 | 757 | 36864 | 48.7 | 76% |
| STD 16×16×32→32, pad 1 | 128 | 288 | 39685 | 2359296 | 59.5 | 93% |

- 小層的利用率主要受限於每 tile 固定開銷（feeder 延遲 4 + skew 14 + drain 8 − 與下個 tile 重疊 4），以及 Cin 小於 8 時補 0 的浪費。
- 大層接近峰值，符合「面積優先」的取捨；之後由 §10 的優化改善。

---

## 9. 合成 / APR 考量（ADFP TSMC 16nm）

- **SRAM macro**：`sram_sp_wrapper` 以參數 `DEPTH`、`WIDTH` 選擇 macro。
  - ADFP 單埠 SRAM 腳位（使用者提供的範例 `TS1N16ADFPCLLLVTA512X45M4SWSHOD`）：`SLP, DSLP, SD, PUDELAY, CLK, CEB, WEB, A, D, BWEB, RTSEL, WTSEL, Q`。
  - wrapper 的接法（P3 已實作）：`SLP / DSLP / SD` 接 0（不使用省電模式）、`BWEB` 接 0（整個 word 寫入）、`RTSEL / WTSEL` 以參數給定（預設 `2'b01`，**待 datasheet 確認建議值**）、`PUDELAY` 不接。
  - 模擬用的 `01_rtl/sim_model/sram_sp_model.v` 與 macro 腳位相同，P5 換成真 macro 時只需改 module 名稱。
  - ADFP 提供的 memory macro（使用者提供完整清單，2026-12-17）。TSMC 命名中 `TS1N` 是單埠 SRAM，`TS6N` 是 two-port register file（一讀一寫，接腳不同）：

    | 種類 | 型號 | words × bits |
    |---|---|---|
    | 單埠 SRAM | `TS1N16ADFPCLLLVTA512X45M4SWSHOD` | 512 × 45 |
    | 單埠 SRAM | `TS1N16ADFPCLLLVTA128X64M4SWSHOD` | 128 × 64 |
    | 單埠 SRAM | `TS1N16ADFPCLLLVTA16X88M2SWSHOD`、`...16X96M2SWSHOD` | 16 × 88、16 × 96 |
    | two-port RF | `TS6N16ADFPCLLLVTA128X64M4FWSHOD`、`...128X32M4FWSHOD` | 128 × 64、128 × 32 |
    | two-port RF | `TS6N16ADFPCLLLVTA16X120M2FWSHOD`、`...16X72M2FWSHOD`、`...16X32M2FWSHOD`、`...32X32M2FWSHOD` | 16 / 32 words |

  - 本設計的 SRAM 只需單埠（Host 寫入與引擎讀取不同時發生），16 / 32 words 的 macro 太淺，所以候選只有 **512 × 45** 與 **128 × 64** 兩種單埠 macro；都比需求小，因此改用多顆 macro 拼接（§9.1）。
  - 選擇方式：`sram_sp_wrapper` 定義 `ADFP_SRAM` 時直接實例化上表的 `TS1N` macro（512 × 45 或 128 × 64），否則使用 pin 相容的行為模型；其他尺寸會實例化不存在的 module，讓 elaboration 直接報錯。

### 9.1 SRAM 拼接（multi-macro wrapper，P3 實作）
`sram_sp_wrapper` 改成通用的拼接 wrapper，對外介面（`ceb / web / addr / d / q`，讀取延遲 1 cycle）**完全不變**，feeder 與 testbench 都不用改。

| 參數 | 意義 |
|---|---|
| `MACRO_WORDS`、`MACRO_BITS`、`MACRO_ADDR_WIDTH` | 單顆 macro 的組態（預設 512、45、9） |
| `COLS = ceil(WIDTH / MACRO_BITS)` | 寬度方向並排的顆數（高位多出的 bit 寫 0、讀出丟棄） |
| `ROWS = ceil(DEPTH / MACRO_WORDS)` | 深度方向的 bank 數 |

- **Bank 選擇**：`bank = addr[ADDR_WIDTH-1:9]`，`addr[8:0]` 接每顆 macro 的 `A`。只有被選到的 bank 拉低 `CEB`（其他 bank 不動作，省功耗）；`WEB`、`D` 共用。
- **讀出**：`bank` 在讀取時暫存一級（`bank_q`），用來從各 bank 的 `Q` 選出結果。未讀取時 `bank_q` 不變，所以 `q` 和單顆 macro 一樣「保持上一次讀出的值」。
- **時序**：只在 SRAM `Q` 之後多一個 2:1（ifmap）或 3:1（weight）mux；兩個 feeder 的 `Q` 之後本來就接暫存器（§4.6、§5.3），不影響「SRAM 輸出不直接進乘法器」的原則。

候選組合（同一顆 SRAM 內使用同一種 macro）：

| SRAM | 需求 | 方案 | 拼接 | macro 數 | 容量使用率 | Q 之後的 mux |
|---|---|---|---|---|---|---|
| IFMAP | 64 × 1024 | A：512 × 45 | 2 寬 × 2 深 | 4 | ≈ 71% | 2:1 |
| IFMAP | 64 × 1024 | B：128 × 64 | 1 寬 × 8 深 | 8 | 100% | 8:1 |
| WEIGHT | 64 × 1152 | A：512 × 45 | 2 寬 × 3 深 | 6 | ≈ 53% | 3:1 |
| WEIGHT | 64 × 1152 | B：128 × 64 | 1 寬 × 9 深 | 9 | 100% | 9:1 |

- 128 × 32 只有 two-port 版本，不列入候選（wrapper 的拼接邏輯仍以 128 × 32 尺寸在 testbench 測試 2 寬 × 9 深的情況）。
- 模擬時每顆 macro 都是 pin 相容的 `sram_sp_model`，P3 的 feeder testbench 以方案 A 同時驗證拼接；`tb_sram_sp_wrapper` 另外測所有拼法。

#### 9.1.1 面積與最終選擇（P5，使用者同意，2026-12-17）
LEF 尺寸（使用者查詢）：

| macro | 尺寸 (µm) | 面積 (µm²) | bit / µm² |
|---|---|---|---|
| `TS1N16ADFPCLLLVTA512X45M4SWSHOD` | 43.025 × 105.552 | 4541.4 | 5.07 |
| `TS1N16ADFPCLLLVTA128X64M4SWSHOD` | 25.745 × 143.856 | 3703.6 | 2.21 |

| SRAM | 方案 | macro 數 | 面積 (µm²) |
|---|---|---|---|
| IFMAP | A：4 × 512 × 45 | 4 | **18,166**（採用） |
| IFMAP | B：8 × 128 × 64 | 8 | 29,629 |
| WEIGHT | A：6 × 512 × 45 | 6 | 27,248 |
| WEIGHT | B：9 × 128 × 64 | 9 | 33,332 |
| WEIGHT | C：4 × 512 × 45（word 0..1023）+ 1 × 128 × 64（word 1024..1151） | 5 | **21,869**（採用） |

- 合計 9 顆 macro、約 **40,035 µm²**（全用 512 × 45 為 45,414 µm²，省約 12%；全用 128 × 64 為 62,961 µm²）。
- 512 × 45 每單位面積的容量是 128 × 64 的兩倍多，所以主體用 512 × 45；只有 WEIGHT 最後 128 word 用 128 × 64，避免為了 128 word 再放一對 512 × 45。
- 實作：`sram_sp_wrapper` 多一組「尾端 bank」參數（`TAIL_WORDS / TAIL_BITS / TAIL_ADDR_WIDTH`）。主體為 `(DEPTH − TAIL_WORDS) / MACRO_WORDS` 個 bank，尾端 bank 是 bank 編號 `MAIN_ROWS`，只在位址落在 `[DEPTH − TAIL_WORDS, DEPTH)` 時啟動；讀出 mux 仍是 3:1。單顆 macro 的實例化（行為模型或 ADFP macro）集中在 `sram_sp_macro`。

### 9.2 其他
- 單一時脈、無 latch、無 clock gating（初版）；SRAM 為 hard macro，在 DC 中以 `.db` 黑盒處理。
- 位址路徑只有拼接、計數器、小型比較器 → critical path 預期為 PE 的乘加。
- 面積主要構成（估）：PE 64 × 49 = 3136 flops + 64 個 8×8 乘法器 + 64 個 32b 加法器；feeder 約 512（row word）+ 288（weight skew）+ 72（座標）+ 小型控制暫存器；SRAM 需求 17 KB，以 macro 拼接實作（§9.1.1，共 9 顆）。
- SDC 初始時脈週期在合成階段掃描決定（P5）。

### 9.3 合成與 GLS 流程（P5；P6 起 core = `conv_acc_core`、testbench = `tb_conv_acc_core.sv`）
| 腳本 | 工作 | 產出 |
|---|---|---|
| `02_syn/run_syn.sh [core\|chip] [period_ns]` | 自動在 `ADFP_IP` 下找 `N16ADFP_StdCelltt0p8v25c.db`、`N16ADFP_SRAM_tt0p8v0p8v25c_100a.db`（`chip` 另找 stdio `.db`），以 `dc_shell` 執行 `scripts/syn.tcl` | `02_syn/<core\|chip>/`：netlist、SDF、SDC、DDC、`reports/`、`syn.log`；最後印出摘要 |
| `02_syn/run_gls.sh [core\|chip] [period_ns] [plusargs]` | 找 stdcell 與 SRAM（`chip` 另加 stdio）的 Verilog 模型，用 VCS 模擬 netlist + SDF，testbench 為 `tb_conv_acc_core` / `tb_chip_top` | testbench 的逐 case 結果與 banner |

- RTL 以 `` `define ADFP_SRAM `` 讀入，所以 `sram_sp_macro` 直接 instance TS1N macro，DC 從 SRAM `.db` 取得時序（hard macro，不合成）。
- `compile_ultra` + `set_max_area 0`：在滿足時脈的前提下壓面積。
- SDC（`scripts/core.sdc`）：
  - 時脈週期由參數決定（預設 1.0 ns），setup uncertainty 5%，hold uncertainty 0.02 ns；clock / reset 為 ideal network（APR 再建樹），reset 設 false path。
  - `set_fix_hold`：SRAM macro 的 A / D / CEB / WEB 需要約 0.09 ns 的 hold，比暫存器的 clock-to-Q 長；第一次合成（1.0 ns）有 88 個 macro 輸入端點 hold 違規（−0.05 ns），所以讓 DC 在這些路徑補 delay cell，GLS ① 才不會在 SRAM 模型觸發時序檢查。違規路徑起點為 `ifmap_feeder` 的 `sram_addr` 暫存器。只設 `set_fix_hold` 時 `compile_ultra` 沒有修（面積完全不變），所以在 `compile_ultra` 之後再跑一次 `compile -incremental_mapping -only_hold_time`。APR 在 CTS 之後會再修一次 hold。
  - 資料輸入 / 輸出各給半個週期：testbench 在負緣驅動、在負緣取樣；到晶片層級時 core 的每個埠都接 `conv_acc_io` 的暫存器（`docs/chip_io_plan.md`）。
- 摘要列出：總面積、macro 面積與顆數、最差 setup slack、TNS、error / latch / 無法解析的 reference / 違反約束的數量（依類別列出；`max_area`、`max_leakage_power` 是最佳化目標，永遠顯示為違反，不算問題）；全部為 0 時印 `SYN CLEAN`。
- 第一次合成（1.0 ns，未修 hold）：總面積 52,318.6 µm²，macro 40,034.6 µm²（與 LEF 計算一致），邏輯約 12,284 µm²；setup slack 0.00（MET）。
- 時脈週期：使用者決定採用 **1.0 ns（1 GHz）**，不再往下探索（2026-12-18）。
- testbench 以 `` `TB_CLK_PERIOD ``（預設 10 ns）設定時脈，GLS 時由 `run_gls.sh` 帶入合成週期。

#### 9.3.1 P5 結果（1.0 ns，tt0p8v25c）
| 項目 | 結果 |
|---|---|
| 總面積 | **52,452.8 µm²** |
| SRAM macro | 40,034.6 µm²（8 × 512×45 + 1 × 128×64，與 LEF 計算一致） |
| 邏輯 | 約 12,418 µm²（其中 hold 修補約 134 µm²） |
| setup / hold | worst slack 0.00（MET）/ 0.00（MET），TNS 0 |
| 檢查 | error 0、latch 0、無法解析的 reference 0、違反約束 0（`SYN CLEAN`） |
| GLS ①（netlist + DC SDF，1.0 ns） | `ALL 22 TESTS PASSED`，cycle 數與 RTL 相同 |

- 模型檔：stdcell `N16ADFP_StdCell.v`（不是 `_pwr` 版本）；SRAM 全部 macro 在同一個 `N16ADFP_SRAM_100a.v`。

---

## 10. 後續優化（P6，各自先開 `plan/*` 規劃）

1. **DW 方案 B（DW 專用資料流）**：DW 模式下改成 ifmap 沿 column 往下 shift、weight 以 column broadcast；column = channel，row = 同一輸出列上的連續 pixel。ifmap SRAM 的 word 格式（一個 pixel 的 8 個 channel）剛好可以每 cycle 餵 8 個 column，不需要改 SRAM 排列。預估 DW 利用率由約 12.5% 提升到約 30%。
2. **Tile overlap**：以 per-column 對角 drain，讓下一個 tile 的 feed 與 drain 重疊 → tile 週期由 RED + 24 降為約 RED + 8。
3. 視合成結果評估：PE 兩級 pipeline、clock gating、縮減 accumulator 寬度（需與規格比對）。

---

## 11. 驗證策略

### 11.1 Python golden model（`00_sim/`）
- 擴充 `generate_golden.py`：
  - 保留既有三種卷積的 NumPy reference 與交叉檢查。
  - 新增多 test case 輸出（`00_sim/golden_data/<case>/`）：`config.txt`、`ifmap_sram.hex`（64b word，§4.1 排列）、`weight_sram.hex`（§5.1 排列）、`golden_out.hex`（HWC INT32）。
  - 新增 layout 自我檢查：用 Python 依 SRAM 排列與 §2.3 迴圈重算一次卷積，必須和 reference 一致。

### 11.2 RTL testbench（`01_rtl/tb/`）
| TB | 對象 | 重點 |
|---|---|---|
| `tb_pe` | `pe` | first / 累加 / drain / 重置、INT8 極值 |
| `tb_pe_array` | `pe_array` | 手動餵 skew 資料，比對矩陣乘法結果 |
| `tb_ifmap_feeder` | `ifmap_feeder` + SRAM model | 位址序列、zero padding、跨列、Cin 遮罩 |
| `tb_weight_feeder` | `weight_feeder` + SRAM model | 位址序列、DW one-hot、skew |
| `tb_conv_acc_core` | core（P6 前為 `tb_conv_acc_top`） | Host 載入 → start → 收集 32-bit 串流 → 依串流順序與 golden 比對、檢查 cycle 數；RTL 與 GLS ① 共用 |

- 輸出格式遵守 `CLAUDE.md` §4（每 case 一行、最後總結 banner），方便截圖回報。

### 11.3 Test matrix
| Case | 模式 | 尺寸 | pad | 目的 |
|---|---|---|---|---|
| pdf_std | STD | 5×5×4 → 8 | 0 | PDF 範例 |
| pdf_dw | DW | 5×5×4 | 0 | PDF 範例 |
| pdf_pw | PW | 5×5×4 → 8 | 0 | PDF 範例 |
| base_std / dw / pw | 三種 | 8×8×8 → 8 | 1 / 1 / 0 | 既有 golden 預設 |
| narrow | STD / DW | 3×7×5 → 3 | 1 | OW < 8 跨列、Cin / Cout 非 8 倍數 |
| odd_ch | 三種 | 6×6×12 → 13 | 1 | 多個 cg、cot 不滿 |
| max | 三種 | 16×16×32 → 32 | 1 | 最大尺寸、位址邊界 |
| extreme | STD | 4×4×8 → 8 | 1 | INT8 −128 / 127 極值 |
| back2back | — | 連續多層 | — | 連續 start、狀態清乾淨 |
| reset_mid | — | — | — | 執行中 reset 後可正常重跑 |

---

## 12. 實作階段

| 階段 | 分支（自 `dev` 分出） | 內容 | 完成條件 |
|---|---|---|---|
| P1 | `feature/golden-model` | Python generator 擴充、layout contract、test vectors | Python 自我交叉檢查 PASS |
| P2 | `feature/pe-array` | `pe`、`pe_array`、unit TB；HW2 遺留檔移至 `01_rtl/legacy/` | VCS 截圖 PASS |
| P3 | `feature/sram-feeders` | SRAM wrapper + model、`ifmap_feeder`、`weight_feeder`、unit TB；`run_rtl.sh` 納入 `sim_model/` | VCS 截圖 PASS |
| P4 | `feature/controller-top` | `conv_ctrl`、`conv_acc_top`、top TB 全 test matrix | 全部 PASS → **`dev` 合併進 `main`**（功能 RTL 大階段） |
| P5 | `feature/synthesis` | SRAM macro 拼接、core 的 DC 腳本與 SDC、合成 ① / GLS ① | 已完成（§9.3.1） |
| P6 | `feature/output-stream` | 方案 A 輸出串流（core 變更） | 見 `docs/chip_io_plan.md` §8 |
| P7 | `feature/chip-io` | IO 介面、pad、合成 ② / GLS ② | 見 `docs/chip_io_plan.md` §8 |
| P8 | `feature/apr` | 整顆晶片 APR、GLS ③ | 完成後 **`dev` 合併進 `main`** |

- P5 之後的晶片層級規劃（三級架構、IO 協定、輸出串流、合成 / GLS / APR 流程）見 **`docs/chip_io_plan.md`**。§10 的選做優化延後到 P8 之後評估。

每個階段完成且使用者確認後，由 Claude 開啟 PR（`feature/*` → `dev`），使用者自行在 GitHub 上 merge；大階段則另開 `dev` → `main` 的 PR。

---

## 13. 待確認事項
1. ADFP SRAM macro：腳位與可用組態已確認（§9、§9.1）；型號、面積與拼法已確認（§9.1.1）；`RTSEL / WTSEL` 建議值未找到，暫用 `2'b01`，P5 以 ADFP 的 Verilog 模型模擬確認。
2. APR 工具（Innovus 或其他）與 ADFP 提供的 flow 範本（P7 前確認）。
