# APR 規劃（P8，Innovus）

> 狀態：**已接受**（使用者，2026-12-18：「接受，照建議做」）。§9-1 的 collateral 路徑在 P8a 開始時確認。
> 前置文件：`docs/chip_io_plan.md`（晶片三級架構、pad 配置 §5、流程 §6）。

---

## 0. 範圍與限制
- 工具：Cadence **Innovus**，以腳本批次執行（`-no_gui`），使用者以截圖回報摘要。
- 對象：合成 ② 的整顆晶片 netlist `02_syn/chip/chip_top_syn.v`（flat APR，不先把 core 做成 hard macro）。
- **工作站無法執行 signoff DRC / LVS**（沒有 Calibre 等 rule deck 流程）。以 Innovus 內建檢查取代，並在文件中明列為限制：
  | 原本 | 取代 | 檢查內容 |
  |---|---|---|
  | DRC | `verify_drc` | 依 tech LEF 規則檢查繞線與 via 的間距、寬度、short |
  | LVS | `verify_connectivity -type all` | layout 的連線與 netlist 是否一致（open、浮接、未繞完） |
  | — | `verifyProcessAntenna` | antenna |
  | — | `checkPlace` | 擺放重疊、偏離 row |
  | 功能 | **GLS ③** | post-layout netlist + SDF 跑全部 golden case |
- 不輸出 GDS 為必要項目（沒有 signoff DRC / LVS 使用它）；若找得到 layer map 檔，順便 `streamOut` 留存。

---

## 1. 輸入檔案

| 類別 | 檔案 | 來源 |
|---|---|---|
| netlist | `chip_top_syn.v` | 合成 ② |
| 時序約束 | `chip_top_syn.sdc`（DC 寫出，含 `chip.sdc` 的內容） | 合成 ② |
| tech LEF | 金屬層、via、site 定義 | **待確認（§9-1）** |
| cell LEF | stdcell、SRAM（兩種 macro）、stdio | stdio 已知：`IP/stdio/N16ADFP_StdIO/LEF/N16ADFP_StdIO.lef`；其餘**待確認** |
| 時序庫 | Liberty `.lib`（Innovus 讀 `.lib`，不讀 `.db`），同一個 corner `tt0p8v…25c` | **待確認**（通常和 `.db` 在同一個 `NLDM` 資料夾） |
| RC | QRC tech file（或 capTable） | **待確認**；沒有的話用 LEF 內的 RC 估計 |

- 這些路徑由 `run_apr.sh` 在 `ADFP_COLLAT`（預設 `/usr/cad/ADFP/Executable_Package/Collaterals`）下自動搜尋，找不到或不只一個時印出 `Error:` 並列出候選，可用環境變數指定（與 `run_syn.sh` 相同的作法）。

---

## 2. Floorplan

### 2.1 晶片尺寸（pad 決定面積）
- pad：`PDCDG_H/V` 與電源 pad 為 33.024 × 49.968 µm（寬 × 深）；`PCORNER` 尺寸待 LEF 確認，先估 49.968 × 49.968。
- 每邊 16 顆 pad（`chip_io_plan.md` §5.2）：邊長 ≥ 2 × 49.968 + 16 × 33.024 ≈ **628.3 µm**，die ≈ 628 × 628 ≈ 395,000 µm²。
- pad 環內的 core 區約 528 × 528 ≈ 279,000 µm²，而 core 只需要約 52,500 µm²（合成 ①：SRAM 40,035 + stdcell 約 12,400）＋ IO 邏輯，使用率只有約 20%。
- 結論：這顆晶片是 **pad-limited**，die 面積由 pad 數量決定，與 core 的面積無關。要再縮小 die 只能減少 pad（見 §9-2 的選項）。
- die 尺寸由腳本依 pad 數與 pad / corner 尺寸計算，對齊 site 格點；pad 之間的空隙以 `PFILLER*` 填滿。

### 2.2 IO 配置
- `03_apr/scripts/chip_top.io`：依 `chip_io_plan.md` §5.2 每邊的順序（左 `clk … in_data[7:0]`、下 `in_data[15:8] … out_data[3:0]`、右 `out_data[17:4]`、上 `out_data[31:18]`），電源 pad 放在每邊中間；四角 `PCORNER`。
- 左右用 `_H`、上下用 `_V`（`chip_io_plan.md` §5.2）；若 Innovus 擺放時報 site / orientation 錯誤，就把 `chip_top.v` 裡兩種名稱互換（只影響 netlist 的 cell 名稱，重跑合成 ②）。
- pad filler：`addIoFiller` 依序用 `PFILLER10080 / 01008 / 00048 / 00001`（由大到小）。

### 2.3 Macro 擺放
- 9 顆 SRAM（IFMAP 4 × 512x45、WEIGHT 4 × 512x45 + 1 × 128x64）以腳本給固定座標，排在 core 區中央附近、pin 朝向 PE 陣列；每顆加 halo（placement blockage，約 2 µm）避免 stdcell 擠在 macro pin 旁。
- core 區很空，主要考量是**縮短線長**（頻率）：SRAM 靠近各自的 feeder，PE 陣列放在兩組 SRAM 之間。stdcell 交給 placer，不另外設 region。

---

## 3. 電源規劃
- 電源網路：`VDD`（core）、`VSS`、`VDDPST`（IO）。`globalNetConnect` 連接 stdcell、SRAM、pad 的電源 pin（實際 pin 名依 LEF）。
- IO 電源：pad 與 pad filler 互相緊鄰，內建的 `VDDPST / VSS / VDD` 電源環自動連通。
- core：core 四周一圈 `VDD / VSS` ring（上層金屬），上面拉垂直與水平 stripe；`sroute` 連接 pad 的電源 pin（`PVDD1CDGM` → core ring）、stdcell 的 follow-pin rail、SRAM 的電源 pin。
- 金屬層、寬度與間距依 tech LEF（§9-1 確認後填入）。

---

## 4. 流程（`03_apr/scripts/apr.tcl`）

| 步驟 | 指令（主要） | 存檔 |
|---|---|---|
| 1. 讀入 | `init_design`（LEF、netlist、MMMC：單一 tt corner、setup / hold 兩個 analysis view） | — |
| 2. Floorplan | `floorPlan`、讀 IO 檔、擺 SRAM、`addIoFiller` | `01_floorplan.enc` |
| 3. 電源 | `globalNetConnect`、`addRing`、`addStripe`、`sroute` | `02_power.enc` |
| 4. Place | `place_opt_design` | `03_place.enc` |
| 5. CTS | `ccopt_design`（時脈源為 `u_pad_clk/C`） | `04_cts.enc` |
| 6. post-CTS 最佳化 | `optDesign -postCTS`、`optDesign -postCTS -hold` | — |
| 7. Route | `routeDesign` | — |
| 8. post-route 最佳化 | `optDesign -postRoute -setup -hold` | `05_route.enc` |
| 9. Filler | stdcell filler（名稱依 stdcell LEF）、`ecoRoute` 修補 | — |
| 10. 檢查 | `checkPlace`、`verify_drc`、`verify_connectivity`、`verifyProcessAntenna`、`timeDesign -postRoute`（含 `-hold`） | `06_final.enc` |
| 11. 輸出 | `saveNetlist`（不含 filler 等 physical cell）、`extractRC` + `write_sdf`、`defOut`、（可選）`streamOut` | — |

- `set_propagated_clock`：CTS 之後時序分析用真實的 clock 延遲（不再是合成時的理想時脈）。
- 優化目標與合成一致：先求面積小（pad-limited 下 core 面積影響不大，所以這一步的重點是**時序收斂**），時脈週期沿用 **1.0 ns**。

---

## 5. 晶片 IO 時序（APR 後的關鍵問題）

CTS 之後，clock 從 `clk` 接腳經過 clock pad 再經過 clock tree 才到 flop，延遲（insertion delay）可能有數百 ps。現在的 IO 約束（合成 ②）是：
- 輸入：testbench 在 negedge 送資料 → `set_input_delay 0.5P`。
- 輸出：testbench 在 negedge 取樣 → `set_output_delay 0.5P`，也就是輸出要在 clock 邊緣後 0.5 ns 內到達接腳。

輸出路徑 = clock insertion delay + flop CK→Q + 輸出 pad（I→PAD 約 0.37 ns），在 1.0 ns 下幾乎不可能在 0.5 ns 內完成。因此建議：
1. **testbench 改在下一個 posedge 之前取樣輸出**（例如 posedge 前 0.1P，以 `` `TB_OUT_STROBE `` 設定），輸入仍在 negedge 送出。
2. `chip.sdc` 的輸出約束改成 `set_output_delay 0.1P`（與 testbench 一致），輸入維持 0.5P。
3. 輸入的 hold：insertion delay 若超過半個週期，輸入暫存器會有 hold 問題；`optDesign -hold` 會在輸入路徑插 delay cell 修正（約束正確即可）。

這是對已驗證的 P7（合成 ② / GLS ②）的小修改：要重跑合成 ② 與 GLS ②，core 不受影響。

實作細節（P8a）：
- `tb_chip_top`：每個 cycle 先在 negedge 驅動輸入，再於 posedge 前 `TB_OUT_SKEW`（預設 0.1）個週期取樣輸出。取樣時的 cycle 編號與原本在 negedge 取樣相同，所以 cycle 數的檢查不變。
- host 要到取樣點才看得到 `busy` 降下，所以：
  - back-to-back 的第二次 `start` 改在 `busy` 降下後的下一個 negedge 送出（接腳上晚 1 個 cycle）；
  - busy 期間的輸入雜訊在預期結束前 3 個 cycle 停止，避免雜訊在 `busy` 降下後被當成有效輸入。
- `02_syn/scripts/chip.sdc`：`set_output_delay 0.1P`；APR 的 SDC 由 `apr.tcl` 產生，內容相同（去掉 DC 專用的指令）。

---

## 6. GLS ③
- `bash 02_syn/run_gls.sh apr [period]`：新增 `apr` 對象，讀 `03_apr/out/chip_top_apr.v` 與 `chip_top_apr.sdf`，testbench 仍是 `tb_chip_top`（與 GLS ② 相同）。
- 時脈週期同 APR；pass 條件同 GLS ②：全部 golden case PASS。

---

## 7. 腳本、目錄與回報

```
03_apr/
  run_apr.sh             # bash run_apr.sh [period_ns]：找 collateral、跑 innovus、印摘要
  scripts/
    apr.tcl              # 主流程（§4）
    mmmc.tcl             # library set / rc corner / constraint mode / analysis view
    chip_top.io          # pad 擺放
  run/                   # 執行目錄（.gitignore）：innovus.log、*.enc、reports/
  out/                   # 輸出（.gitignore）：chip_top_apr.{v,sdf,def[,gds]}
```

- `run_apr.sh` 只做 APR（CLAUDE.md 的腳本職責分離）；GLS ③ 由 `02_syn/run_gls.sh apr` 執行。
- 摘要（一張截圖可讀完）：
  - die / core 尺寸、stdcell 使用率
  - setup WNS / TNS、hold WNS（post-route）
  - `verify_drc` 違規數、`verify_connectivity` 錯誤數、antenna 違規數、`checkPlace` 錯誤數
  - 最後一行 `APR CLEAN` / `APR HAS ISSUES`
- 工作站同步：上傳 `03_apr/`（以及修改到的 `01_rtl/`、`02_syn/`）。

---

## 8. 實作階段（P8 細分）

| 階段 | 分支 | 內容 | 完成條件 |
|---|---|---|---|
| P8a | `feature/apr-floorplan` | §5 的 IO 時序修改（testbench、`chip.sdc`）並重跑合成 ② / GLS ②；`run_apr.sh` 跑到步驟 3（floorplan + 電源） | 合成 ② `SYN CLEAN`、GLS ② PASS；floorplan 截圖（pad 環、SRAM、電源）無錯誤 |
| P8b | `feature/apr-route` | 步驟 4–11 | `APR CLEAN` |
| P8c | `feature/apr-gls` | `run_gls.sh apr`、GLS ③ | GLS ③ 全部 PASS → **`dev` 合併進 `main`** |

- 第一次跑 Innovus 時錯誤多半來自 collateral 路徑、pin 名稱、site 名稱，分段可以讓每次截圖只處理一小段。
- P8a 的指令：`bash 03_apr/run_apr.sh floorplan [period]`（不寫 stage 時預設就是 `floorplan`）。

### 8.1 Collateral（使用者查詢，2026-12-18）
| 類別 | 檔案（`Collaterals/` 之下） |
|---|---|
| tech LEF | `Tech/APR/N16ADFP_APR_Innovus/N16ADFP_APR_Innovus_11M.10a.tlef` |
| cell LEF | `IP/stdcell/N16ADFP_StdCell/LEF/lef/N16ADFP_StdCell.lef`、`IP/sram/N16ADFP_SRAM/LEF/N16ADFP_SRAM_100a.lef`、`IP/stdio/N16ADFP_StdIO/LEF/N16ADFP_StdIO.lef` |
| Liberty | `N16ADFP_StdCelltt0p8v25c.lib`（NLDM）、`N16ADFP_SRAM_tt0p8v0p8v25c_100a.lib`、`N16ADFP_StdIOtt0p8v1p8v25c.lib` |
| QRC | `Tech/RC/N16ADFP_QRC/{worst,best}/qrcTechFile`（沒有 typical：setup 用 worst、hold 用 best） |
| 不使用 | `IP/bondpad`（bond pad）、`IP/pll`、`Tech/LVS`（Pegasus，工作站不能跑） |

---

## 9. 待確認事項
1. **ADFP 的 APR collateral**：tech LEF、stdcell / SRAM 的 LEF、Liberty `.lib`、QRC tech file 的位置，以及是否有 Innovus 的範例設定（例如 `.tlef`、`*.view`、layer map）。
2. ~~是否要減少 pad 以縮小 die~~：**採方案 1，維持 64 顆 pad**（使用者確認）。原本的選項：
   - 方案 1（建議，維持現狀）：64 顆 pad，die 約 628 × 628 µm。P7 已驗證，不需改動。
   - 方案 2：`out_data` 改 16 bit（每個 INT32 分 2 拍送出）、`in_data` 改 8 bit，訊號 pad 56 → 34、總數約 42、每邊 11 顆，die 約 463 × 463 µm（面積約 −46%）。代價：輸出串流變成 2 cycle 一筆（max case 多 8,192 cycle：`max_std` +17%、`max_dw` +42%、`max_pw` +56%），載入資料的時間加倍；P7 的 `conv_acc_io` / core 輸出 / testbench 要重做與重新驗證。
3. ~~§5 的 IO 時序修改~~：**同意**，於 P8a 實作。
4. ~~APR 時脈週期~~：先用 1.0 ns；post-route 收斂不了時**可放寬到 1.1–1.2 ns**（使用者確認）。
