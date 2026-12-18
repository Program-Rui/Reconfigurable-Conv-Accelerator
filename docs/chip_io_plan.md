# 晶片層級（IO 介面與 pad）規劃

**狀態：使用者已接受（2026-12-18）。**

本文件規劃從「core」到「可 APR 的整顆晶片」的部分：三級架構、窄化的 IO 協定、core 輸出改為串流（方案 A）、合成 / GLS / APR 的流程，以及實作階段。core 本身的架構見 `docs/architecture_plan.md`。

---

## 0. 已確認的決策（使用者，2026-12-17）
- 晶片要放 IO pad，最後做**整顆晶片**的 APR。
- 分三級：① core、② SIPO / PISO（把 core 的寬介面轉成少量接腳）、③ pad。
- 輸出採用**方案 A**：放慢 drain，以 PE 陣列本身當輸出緩衝，幾乎不增加面積；代價是每個 tile 需多花輸出時間（§4.4）。
- 使用的 ADFP 資料：SRAM、stdcell、stdio，corner 為 `tt0p8v0p8v25c`。

---

## 1. 三級架構

```
chip_top                      (level 3: pad ring, structural netlist)
 ├─ input pads  : clk, rst_n, start, in_valid, in_cmd[1:0], in_data[15:0]
 ├─ output pads : busy, out_valid, out_data[31:0]
 ├─ power / ground / corner pads
 └─ conv_acc_io               (level 2: IO interface, RTL)
     ├─ input registers, reset synchronizer
     ├─ SIPO : 4 x 16-bit beats -> 64-bit word, write address counters
     ├─ config register (written through the same input bus)
     ├─ output registers
     └─ conv_acc_core         (level 1: today's conv_acc_top, renamed)
         ├─ conv_ctrl (paced drain + lane select = the PISO of option A)
         ├─ ifmap_feeder / weight_feeder
         ├─ IFMAP / WEIGHT SRAM (sram_sp_wrapper, 9 ADFP macros)
         └─ pe_array (8 x 8)
```

| 層級 | 模組 | 檔案 | 寫法 |
|---|---|---|---|
| 1 | `conv_acc_core` | `01_rtl/rtl/conv_acc_core.v`（由 `conv_acc_top.v` 改名） | RTL |
| 2 | `conv_acc_io` | `01_rtl/rtl/conv_acc_io.v` | RTL |
| 3 | `chip_top` | `01_rtl/rtl/chip_top.v` | 手寫結構化 netlist，只 instance pad cell 與 `conv_acc_io` |

- 方案 A 的「PISO」其實就是 drain 的節奏控制加一個 8 選 1 mux，和 drain 共用計數器，所以放在 core 的 `conv_ctrl` 最省；level 2 只做 SIPO、config 暫存器與 IO 邊界的暫存器。
- 所有 IO 訊號在 pad 與邏輯之間都只隔一級 flop（輸入進來、輸出出去都是 flop 直接接 pad），讓晶片層級的 IO 時序和 core 的內部時序分開，合成 ② 只要設定簡單的 input / output delay。
  - 輸入：`conv_acc_io` 先打一級暫存器。
  - 輸出（P7 細化）：`busy`、`out_valid`、`out_data` 在 core 內本來就是 flop 的輸出（`conv_ctrl` 的 `busy / out_valid`、`conv_acc_core` 的 `out_data`），中間沒有組合邏輯，所以**不再多打一級**，省下 34 個 flop。

---

## 2. 接腳表（預設，共 56 根訊號腳 + 電源腳）

| 接腳 | 方向 | 寬度 | 說明 |
|---|---|---|---|
| `clk` | in | 1 | 唯一時脈 |
| `rst_n` | in | 1 | 非同步低態重置（晶片內做同步解除，§3.5） |
| `start` | in | 1 | 開始一層運算（`busy = 0` 時有效） |
| `in_valid` | in | 1 | 本 cycle 的 `in_cmd / in_data` 有效 |
| `in_cmd` | in | 2 | 0 = IFMAP、1 = WEIGHT、2 = CONFIG、3 = 保留（忽略） |
| `in_data` | in | 16 | 輸入資料（一個 64-bit word 分 4 拍） |
| `busy` | out | 1 | 運算中；由 1 變 0 即代表整層完成 |
| `out_valid` | out | 1 | 本 cycle 的 `out_data` 是一個輸出值 |
| `out_data` | out | 32 | 一個 INT32 輸出值 |

- 輸入 22 根、輸出 34 根，合計 **56 根訊號腳**。電源 / 接地 pad 的數量依 stdio 的 ESD 與電流規則決定（P7 查 IO library 文件）。
- 拿掉的接腳及理由：
  - `done`：`busy` 的下降緣等同 `done`。
  - `out_last`：輸出順序與數量是固定的（§4.3），host 可以自己數。
  - 寫入位址：改成晶片內自動遞增（§3.2）。
  - `out_pixel / out_oc_base / out_lane_mask`：同上，順序固定。
- core 內部仍保留 `done`、`out_last`，供 core 層級的 testbench 檢查。
- `in_data` 固定 16 bit（使用者確認 pad 數沒有上限，2026-12-17）。不再加寬：多出來的 pad 只會讓 pad ring 變大，而載入時間不算在運算時間內。

---

## 3. 輸入協定與 SIPO（`conv_acc_io`）

### 3.1 拍與 word
- 一個 64-bit word 分 4 拍送（`IN_W = 16`），**低位先送**：第 k 拍是 `word[16k+15 : 16k]`。
- 4 拍內 `in_cmd` 必須相同；拍與拍之間可以有空檔（`in_valid = 0`）。
- SIPO = 48-bit 移位暫存器 + 2-bit 拍計數器。第 4 拍進到輸入暫存器的那個 cycle，`{第 4 拍, 移位暫存器}` 直接當作寫入資料送到 core 的 host 埠（同一個 cycle 寫入 SRAM），不另外存一個 64-bit word 暫存器（P7 細化，省 64 個 flop）。
- 保留的 `in_cmd = 3` 也照樣計拍，只是組好的 word 被丟掉，所以不會打亂 4 拍的對齊。

### 3.2 目的地與位址
| `in_cmd` | 寫入 | 位址 |
|---|---|---|
| 0 IFMAP | IFMAP SRAM（64 × 1024） | 內部計數器 `ifmap_wa`，每寫一個 word 加 1 |
| 1 WEIGHT | WEIGHT SRAM（64 × 1152） | 內部計數器 `weight_wa`，每寫一個 word 加 1 |
| 2 CONFIG | config 暫存器 | — |

- **寫 CONFIG 會把兩個位址計數器歸 0**；rst_n 也會。一般的使用順序是：CONFIG → IFMAP word 0..N−1 → WEIGHT word 0..M−1 → `start`。
- 檔案格式沿用 P1 的 `ifmap_sram.hex` / `weight_sram.hex`，host 依序送出即可（不需要送沒用到的位址）。
- `busy = 1` 時 SIPO 完全不動作（`in_valid` 被忽略，計數器不變）。精確地說：`busy` 接腳為 1 的那個 cycle 送進來的 `in_valid` 與 `start` 在進入輸入暫存器時就被丟掉，進到暫存器之後若 core 已經 busy 也不處理；所以 host 在 busy 期間送什麼都沒有影響，`busy` 降下的那一刻也沒有競爭（P7 細化）。

### 3.3 CONFIG word 的位元配置（欄位對齊 byte，方便看 hex）
| 位元 | 欄位 | 範圍 |
|---|---|---|
| `[1:0]` | mode | 0 STD、1 DW、2 PW |
| `[8]` | pad | 0 / 1 |
| `[20:16]` | H | 1..16 |
| `[28:24]` | W | 1..16 |
| `[37:32]` | Cin | 1..32 |
| `[45:40]` | Cout | 1..32 |
| 其他 | 保留，寫 0 | |

config 暫存器只存 25 個有用的 bit，接到 core 的 `cfg_*`；core 仍在 `start` 時自行鎖存與推導（不變）。

### 3.4 `start`
- `start` 和輸入資料一樣先打一級暫存器。最後一拍在進入輸入暫存器的那個 cycle 就寫進 SRAM，所以 **`start` 可以緊接在最後一拍的下一個 cycle**，不會比最後一筆寫入更早到 core。
- 因為多了這一級，從 `start` 接腳到 `busy` 接腳降回 0，比 core 的 cycle 數（§4.2）多 1 個 cycle。
- `busy = 1` 時的 `start` 被忽略（core 原本的行為）。

### 3.5 重置
- `rst_n` 經 pad 進來後接一個 2 級的 reset synchronizer：非同步拉低、同步放開，避免 reset 放開時不同 flop 在不同 cycle 離開重置。晶片內所有 flop 都用同步化後的 `rst_n`。

---

## 4. 輸出串流（方案 A：core 變更）

### 4.1 原理
- 現在的 drain：最後一步之後連續 8 個 cycle 往下推，每個 cycle 從底列送出 8 個 INT32（256 bit）。
- 方案 A：底列一次只送一個 INT32，用 8 選 1 mux 依序選 lane；選完一列的有效 lane 後才 drain（往下推）一次。
- 等待期間 PE 的累加值會自然保持：feeder 在 tile 之間送的 ifmap / weight 都是 0（`acc <= acc + 0`），`first` 旗標也是 0，**PE 與 PE 陣列完全不用改**。

### 4.2 每個 tile 的時序（pc = `issue_last` 之後的 cycle 數，與現在相同的定義）
1. pc 17：最後一步更新 PE(7, 7)；pc 18 起底列（row 7）已是最終值。
2. 從 pc 18 開始依序處理 8 個 beat（row 7 → row 0）：
   - 該列的 pixel 有效（p < OH·OW）：送出 lane 0..L−1，每個 cycle 一個 INT32；送最後一個 lane 的同一個 cycle 拉 `drain`。
   - 該列的 pixel 無效（最後一個 pixel tile 的尾端）：不送出，只花 1 個 cycle `drain`。
   - L = 這個 channel tile 的有效 lane 數（8，或最後一個 channel tile 的 `Cout mod 8`；DW 用 Cin）。
3. 最後一次 `drain` 的下一個 cycle 才發出下一個 tile 的 `tile_start`（或整層結束時的 `done`）。
   - 理論上可以提早 3 個 cycle（和現在一樣與 drain 重疊），但要多一組「剩餘 cycle」計數；每個 tile 只差 4 個 cycle（最大層約 1%），以面積優先採簡單做法。
- 每個 tile 的 cycle 數：**RED + 18 + N<sub>drain</sub>**，N<sub>drain</sub> = (有效列數 × L) + (無效列數)。
- 整層：**Σ<sub>tile</sub> (RED + 18 + N<sub>drain</sub>) + 1**（從 core 的 `start` 到 `done`）。晶片接腳上再加上 IO 暫存器的固定延遲。
- 控制器只多兩個 3-bit 計數器（列、lane），原本固定的 pc 18..25 drain 改成依計數器結束；`num_pix` 的比較沿用。

### 4.3 輸出順序（host 與 testbench 依此重排）
```
for pt in 0 .. ceil(P/8)-1            # pixel tile
  for ot in 0 .. ceil(NOC/8)-1        # channel tile (NOC = Cout, or Cin for DW)
    for r in 7 .. 0                   # row 7 first (drain direction)
      p = 8*pt + r ; skip if p >= P
      for j in 0 .. L-1               # valid lanes only
        output y[p][8*ot + j]         # p = oy*OW + ox
```
- 總輸出數 = OH · OW · NOC，每個值只出現一次，不會送出無效 lane 或無效 pixel。
- 每個 tile 內的 pixel 是**由大到小**（因為 drain 往下推、row 7 先出）。若要改成由小到大，需要把 row 與 pixel 的對應反過來，會動到 ifmap feeder 的座標產生器，所以不採用。

### 4.4 效能影響（以 P1 的 test matrix 計算）
| 測例 | 現在 cycles | 方案 A cycles | 增加 | 輸出數 |
|---|---|---|---|---|
| PDF STD 5×5×4→8 | 193 | 260 | +35% | 72 |
| PDF DW 5×5×4 | 193 | 224 | +16% | 36 |
| PDF PW 5×5×4→8 | 125 | 312 | +150% | 200 |
| STD 8×8×8→8, pad 1 | 757 | 1233 | +63% | 512 |
| STD 6×6×12→13, pad 1 | 1665 | 2097 | +26% | 468 |
| STD 16×16×32→32, pad 1 | 39685 | 47361 | **+19%** | 8192 |
| DW 16×16×32, pad 1 | 12037 | 19713 | +64% | 8192 |
| PW 16×16×32→32 | 6917 | 14593 | +111% | 8192 |

- STD 的大層（RED 大）影響最小；**PW 與 DW 的 RED 小，增加比例大**。
- 32 根輸出腳每個 cycle 最多送一個 INT32，所以任何方案的下限都是「輸出數」個 cycle（例如最大 PW 層 ≥ 8192）。方案 B（輸出緩衝、與下一個 tile 重疊）可以讓 DW / PW 接近這個下限，但要多約 2048 個 flop 或一顆小 SRAM。若之後效能比面積重要，可再開規劃改成 B。

### 4.5 core 介面變更
| 移除 | 新增 / 保留 |
|---|---|
| `out_data[255:0]`、`out_lane_mask`、`out_pixel`、`out_oc_base` | `out_data[31:0]`（新）、`out_valid`、`out_last`、`done`（保留） |

`out_data` 由 core 內的暫存器輸出（8 選 1 mux 之後打一級），不直接接 PE 的累加器。

---

## 5. Pad 層（`chip_top`）

### 5.1 ADFP stdio 的 cell（使用者查詢，2026-12-18）
| cell | 腳位 | 用途 |
|---|---|---|
| `PDCDG_H` / `PDCDG_V` | `I, OEN, IE, C, PAD` | 雙向訊號 pad（`_H` / `_V` 為兩種擺放方向） |
| `PVDD1CDGM_H` / `_V` | 無訊號腳 | core 電源 pad（VDD） |
| `PVDD2CDGM_H` / `_V` | 無訊號腳 | IO 電源 pad（VDDPST） |
| `PCORNER` | 無 | 四個角落 |
| `PFILLER00001 / 00048 / 01008 / 10080` | 無 | pad 之間的填充 |
| `PRCUT_H` / `_V` | 無 | 電源環切斷（只有一個電源域，不使用） |

- `PDCDG` 腳位（TSMC IO 慣例）：`I` 是 core 往外送的資料，`OEN` 低態有效的輸出致能，`IE` 輸入致能，`C` 是送進 core 的資料，`PAD` 接外部。
  - 輸入腳：`OEN = 1`、`IE = 1`、`I = 0`，使用 `C`。
  - 輸出腳：`OEN = 0`、`IE = 0`、`I = 訊號`，`C` 不接。
  - 沒有專用的 clock pad，`clk` 也用輸入腳的接法。
- ADFP 沒有獨立的 VSS pad cell（電源 pad 與 corner / filler 都帶 `VSS` 腳）；VSS 的接法在 APR（P8）依 LEF 處理。

### 5.2 Pad 配置（64 顆，每邊 16 顆）
沒有電源規則的文件，先採每邊各 1 顆 core 電源（`PVDD1CDGM`）與 1 顆 IO 電源（`PVDD2CDGM`），共 8 顆；APR 時若 IR drop 或 ESD 檢查需要再增加。

| 邊 | 訊號 pad（14 顆）＋ 電源 2 顆 |
|---|---|
| 左 | `clk`、`rst_n`、`start`、`in_valid`、`in_cmd[1:0]`、`in_data[7:0]` |
| 下 | `in_data[15:8]`、`busy`、`out_valid`、`out_data[3:0]` |
| 右 | `out_data[17:4]` |
| 上 | `out_data[31:18]` |

- LEF（使用者查詢）：`PDCDG_H` 與 `PDCDG_V` 的 SIZE 都是 33.024 × 49.968 µm，差別在 `PDCDG_H` 允許 `R90` 旋轉、使用 `N16ADFP_StdIO_pad_h` site，`PDCDG_V` 只允許 `X Y` 鏡射、使用 `N16ADFP_StdIO_pad_v` site。FinFET 製程的電晶體方向不能隨意旋轉，所以兩種 cell 分別給兩個方向的邊用：不旋轉就放得上的上下兩邊用 `_V`，要轉 90° 的左右兩邊用 `_H`（與 `chip_top.v` 一致）。兩者面積相同，合成結果不受影響；P8 依 floorplan 的 IO site 最後確認，若相反只需互換 cell 名稱。
- 實際的 pad 順序在 APR 的 IO 配置檔決定；netlist 只需要每顆 pad 的方向正確。

### 5.3 netlist 與模擬
- `chip_top.v` 只有 instance，沒有邏輯：56 顆 `PDCDG`、8 顆電源 pad、`conv_acc_io`；tie-off 用常數 `1'b0 / 1'b1`（合成時換成 tie cell）。corner 與 filler 在 APR 加入。
- 合成 ② 對所有 pad 設 `dont_touch`（電源 pad 沒有接線，不設的話會被當成無用的 cell 刪掉）。
- clock pad：APR 做 CTS 之前，`u_pad_clk` 的輸出直接推所有 flop 的 clock pin，DC 算出的 PAD→C 延遲約 547 ns（第一次 GLS ② 因此 clock 被濾掉、全部 FAIL）。合成時的時序分析用的是理想時脈（latency 0），所以寫 SDF 前把 clock pad 的 PAD→C、IE→C 標成 0，讓 GLS ② 與合成的時序假設一致；真實的 clock 延遲在 APR 的 CTS 之後由 GLS ③ 驗證。`run_syn.sh chip` 的摘要會印出 SDF 裡的這個值，不是 0 就判為 `SYN HAS ISSUES`。
- RTL 模擬：`01_rtl/sim_model/` 放 pad 的行為模型（與 ADFP cell 同名、同腳位，只做 `PAD = OEN ? z : I`、`C = IE ? PAD : 0`），不進合成；GLS 改用 ADFP 的 stdio Verilog 模型。

---

## 6. 合成、GLS 與 APR 流程

| 步驟 | 對象 | 輸入 | 產出 | 驗證 |
|---|---|---|---|---|
| 合成 ① | `conv_acc_core` | core RTL、stdcell + SRAM `.db` | core netlist、SDF、面積 / 時序報告 | — |
| GLS ① | core netlist | 同 core RTL 的 testbench | — | 全部 golden case PASS |
| 合成 ② | `chip_top`（pad + io + core 一起） | 全部 RTL、stdcell + SRAM + stdio `.db` | chip netlist、SDF | — |
| GLS ② | chip netlist（pre-layout） | chip testbench | — | 全部 golden case PASS |
| APR | 整顆晶片（flat，不先把 core 做成 hard macro） | 合成 ② 的 netlist、SDC、LEF | layout、post-layout netlist、SDF | DRC / LVS |
| GLS ③ | post-layout netlist | chip testbench | — | 全部 golden case PASS |

- pad 層沒有東西要合成，所以合成是兩次；GLS 是三次。
- 合成 ① 用來找 core 的最高頻率與面積（最佳化都在這一步做）；合成 ② 使用相同的時脈週期，再加上 IO delay。
- 目錄：`02_syn/core/`、`02_syn/chip/`、`03_apr/`；腳本與 `run_rtl.sh` 相同的原則，每個腳本只做一件事。
- 腳本（P7）：合成與 GLS 共用同一組腳本，以第一個參數選擇對象。
  - `bash 02_syn/run_syn.sh [core|chip] [period]`：預設 `core`；`chip` 時多搜尋 stdio 的 `.db`（`N16ADFP_StdIOtt0p8v1p8v25c.db`，使用者確認；可用 `IO_DB` 指定），SDC 用 `scripts/chip.sdc`，對所有 pad 設 `dont_touch`。DC 腳本改名為 `scripts/syn.tcl`（core 與 chip 共用）。
  - `bash 02_syn/run_gls.sh [core|chip] [period] [plusargs]`：`chip` 時多加 stdio 的 Verilog 模型（`N16ADFP_StdIO.v`，可用 `IO_V` 指定），testbench 為 `tb_chip_top`；模擬目錄為 `02_syn/gls_core/`、`02_syn/gls_chip/`。
- testbench 不需要切換：GLS 直接把 netlist 換成 RTL 的同名 module，時脈週期由 `+define+TB_CLK_PERIOD` 帶入；golden data 相同。

---

## 7. 驗證
- **core testbench**（`tb_conv_acc_core.sv`，由 `tb_conv_acc_top.sv` 改名修改）：依 §4.3 的順序檢查串流、輸出數、`out_last`、`done`，以及 §4.2 的精確 cycle 數；保留 busy 期間的雜訊、back-to-back、執行中 reset。用於 RTL 與 GLS ①。
- **chip testbench**（`tb_chip_top.sv`）：只透過 56 根接腳操作——以 §3 的協定送 CONFIG / IFMAP / WEIGHT、拉 `start`、收 `out_data` 串流並比對 golden、檢查 `busy` 與 cycle 數；包含 busy 期間的輸入雜訊與執行中 reset。用於 RTL、GLS ②、GLS ③。
- golden data 不變（checksum `6798D82D`）；輸出順序由 testbench 依 config 計算，不需要新的 golden 檔。
- `acc_model.py` 的 cycle 估算改為 §4.2 的公式。

---

## 8. 實作階段（取代 `architecture_plan.md` §12 的 P5 之後）

| 階段 | 分支 | 內容 | 完成條件 |
|---|---|---|---|
| P5 | `feature/synthesis` | SRAM 拼接；core 的 DC 腳本與 SDC；合成 ①、GLS ① 流程（以目前的 core 建立 baseline） | **已完成**（PR #9）：1.0 ns `SYN CLEAN`、52,452.8 µm²、GLS ① 22/22（`architecture_plan.md` §9.3.1） |
| P6 | `feature/output-stream` | 方案 A：`conv_ctrl` 節奏化 drain、core 改名與介面變更、core testbench 更新；重跑合成 ① / GLS ① | **已完成**：RTL `tb_conv_acc_core` 22/22、合成 ① 1.0 ns `SYN CLEAN`、GLS ① 22/22（使用者回報，2026-12-18） |
| P7 | `feature/chip-io` | `conv_acc_io`、`chip_top`（pad）、chip testbench；合成 ②、GLS ② | **已完成**：RTL `tb_chip_top` 22/22、合成 ② 1.0 ns `SYN CLEAN`（173,716.6 µm²，含 64 顆 pad；SRAM + pad 等 macro 68,384.4 µm²）、GLS ② 22/22（使用者回報，2026-12-18） |
| P8 | `feature/apr-*`（細分見 `apr_plan.md` §8） | 整顆晶片 APR（Innovus）、內建檢查取代 DRC / LVS、GLS ③ | 完成後 **`dev` 合併進 `main`**；規劃見 `docs/apr_plan.md` |

- 原本的選做優化（DW 專用資料流、tile overlap）延後到 P8 之後再評估；tile overlap 在方案 A 下效益很小。

---

## 9. 待確認事項
1. ~~pad 總數上限~~：沒有上限（已確認）。
2. ~~stdcell 的 `.db`~~：`N16ADFP_StdCelltt0p8v25c.db`（已確認；路徑由合成腳本自動搜尋）。
3. ~~stdio 的 pad cell 名稱與腳位~~：見 §5.1（已確認）。LEF 尺寸與 `.db`（§5.2、§6）也已確認。仍待確認：stdio Verilog 模型的檔名（GLS ②）、電源 pad 數量規則（P8）。
4. ~~APR 工具~~：Innovus；工作站無法跑 DRC / LVS（使用者確認）。其餘見 `docs/apr_plan.md` §9。
