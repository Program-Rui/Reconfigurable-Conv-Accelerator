# Golden Model 與測試向量格式

> 對應階段：P1 `feature/golden-model`
> 架構依據：`docs/architecture_plan.md` §2、§4、§5、§11

## 1. 檔案組成（`00_sim/`）
| 檔案 | 用途 |
|---|---|
| `conv_ref.py` | 數學參考實作（Standard / Depthwise / Pointwise），以及 im2col 交叉檢查 |
| `acc_model.py` | 硬體常數、SRAM 排列（layout contract）、硬體排程行為模型 `emulate()` |
| `test_cases.py` | 測試矩陣（21 個 case） |
| `generate_golden.py` | CLI：產生並驗證測試向量 |
| `gen_golden.sh` | 工作站用的包裝腳本：檢查 python3 版本後執行 `generate_golden.py` |
| `golden_data/` | 產生的測試向量（**不 commit**，列在 `.gitignore`；在工作站上產生，見 §3.1） |

## 2. 三重驗證
每個 case 在寫檔前都必須通過以下檢查，任何一項失敗就不會寫出任何檔案：
1. **Loop reference**（`conv_ref.reference`）：直接依卷積公式計算。
2. **im2col cross-check**（`conv_ref.cross_check`）：把每個輸出的 K×K×Cin 視窗攤平成向量，以內積獨立重算一次。
3. **SRAM 排程模型**（`acc_model.emulate`）：只讀打包後的 SRAM 映像，依硬體的 tile 迴圈、歸約順序（`cg → m → n → c_lo`）、zero padding、channel 遮罩、DW one-hot 與往下 drain 重新計算。結果必須與 reference 完全一致。

第 3 項同時驗證了 layout contract 與迴圈順序，RTL 只要照同樣的規則讀 SRAM 就會得到相同結果。另外已用突變測試確認：只要翻轉 ifmap 或權重 SRAM 中實際會用到的任何一個 bit，或把 byte 順序反過來，第 3 項檢查都會失敗。

## 3. 使用方式
```
cd 00_sim
python generate_golden.py                 # 產生全部 case（同時更新 case_list.txt、summary.txt）
python generate_golden.py --case pdf_std  # 只產生指定 case（可重複指定）
python generate_golden.py --check-only    # 只跑檢查，不寫檔
python generate_golden.py --custom my_case --mode std --height 8 --width 8 --cin 8 --cout 8 --padding 1
```
- 需求：**只需要 Python 3.6 以上**（全部使用標準函式庫，不需要 NumPy 或任何第三方套件）。
- 亂數 seed 由 case 名稱的 CRC32 決定，可加 `--seed-offset` 位移。
- 資料由 Python 內建 `random.Random(seed).getrandbits()` 產生，這個亂數序列在各 Python 3 版本間保持不變，所以**任何機器產生的測資都完全相同**。
- 結束時會印出 `DATA CHECKSUM`（所有 case 的 SRAM 映像與 golden 輸出的 CRC32），同時寫進 `summary.txt` 最後一行。目前版本的正確值為 **`6798D82D`**；工作站產生後只要比對這個值，就能確認資料和開發端一致。
- 資料範圍：`random` 為完整 INT8 [−128, 127]；`extreme` 只用 −128 與 127。

### 3.1 在工作站產生
- 產生測資與跑 RTL **分成兩個獨立腳本**：
  - `00_sim/gen_golden.sh`：只負責產生並驗證測資（只需要 python3）。
  - `01_rtl/run_rtl.sh`：只負責 VCS 編譯 / 模擬 / Verdi，不會產生測資。
- 流程：先執行 `bash 00_sim/gen_golden.sh`（可在任何目錄下執行，參數會原樣傳給 `generate_golden.py`；預設用 `python3`，可用 `PYTHON=<interpreter>` 指定其他直譯器），確認最後一行的 `DATA CHECKSUM`，再到 `01_rtl/` 執行 `run_rtl.sh`。
- pull 到新版產生器或 test case 後，要重新執行 `gen_golden.sh`。
- 找不到 python3、或版本低於 3.6 時，`gen_golden.sh` 會印出 `ERROR` 並結束。

## 4. 輸出格式（`golden_data/<case>/`）
| 檔案 | 內容 | 給誰用 |
|---|---|---|
| `config.txt` | 一行 10 個整數（見 §4.1） | TB 以 `$fscanf` 讀取 |
| `ifmap_sram.hex` | 1024 行 × 16 hex digits（64-bit），依位址排列 | TB 以 `$readmemh` 讀入，再經 host 埠寫進 SRAM |
| `weight_sram.hex` | 1152 行 × 16 hex digits，前 `WEIGHT_WORDS` 筆有效，其餘為 0 | 同上 |
| `golden_out.hex` | `NUM_OUT` 行 × 8 hex digits（INT32 two's complement），HWC 排列 | TB 比對 |
| `golden_out.txt` | 同上，有號十進位 | 人工除錯 |
| `input_fmap.txt` | 輸入（H, W, Cin）HWC，有號十進位 | 人工除錯 |
| `weight.txt` | 權重：STD / PW 為 HWIO，DW 為 (3, 3, Cin)，有號十進位 | 人工除錯 |
| `README.txt` | 該 case 的摘要 | 人工閱讀 |

頂層另有：
- `golden_data/case_list.txt`：所有 case 名稱，一行一個，給 top TB 依序執行。
- `golden_data/summary.txt`：所有 case 的 tile 數、MAC 數、cycle 數與利用率。`est_cycles` 與 RTL 從 `start` 到 `done` 的實際 cycle 數完全相同：P6 起為 Σ<sub>tile</sub> (RED + 18 + N<sub>drain</sub>) + 1（`docs/chip_io_plan.md` §4.2）。

### 4.4 RTL 使用方式（P6 起）
`01_rtl/tb/tb_conv_acc_core.sv` 依 `case_list.txt` 逐一讀取上述檔案，經 host 埠載入 SRAM 後執行，並依串流順序（`docs/chip_io_plan.md` §4.3）比對：
```
bash 00_sim/gen_golden.sh                      # 先在工作站產生 golden_data
cd 01_rtl && bash run_rtl.sh conv_acc_core     # 全部 case
```
- `run_rtl.sh` 編譯完會留下 `01_rtl/simv`；之後可直接執行 `./simv +CASE=<name>` 只跑一個 case，或 `./simv +GOLDEN_DIR=<dir>` 指定其他資料夾（預設 `../00_sim/golden_data`）。

### 4.1 `config.txt`
```
MODE H W CIN COUT PAD OH OW NUM_OUT WEIGHT_WORDS
```
| 欄位 | 說明 |
|---|---|
| `MODE` | 0 = STD、1 = DW、2 = PW（與 RTL `cfg_mode` 編碼相同） |
| `H W CIN COUT PAD` | 層設定；DW 的 `COUT` 等於 `CIN` |
| `OH OW` | 輸出尺寸 |
| `NUM_OUT` | 輸出 word 數 = OH · OW · COUT |
| `WEIGHT_WORDS` | weight SRAM 實際使用的 word 數 |

### 4.2 SRAM word 的 byte 排列
- 64-bit word 中 byte i 位於 bits `[8i+7 : 8i]`（byte 0 = LSB）；hex 字串最左邊是 byte 7。
- **ifmap**：位址 `{cg[1:0], y[3:0], x[3:0]}`；byte i = channel `8·cg + i`；超出 Cin 的 byte 為 0；未使用的位址為 0。
- **weight**（消耗順序）：

| 模式 | 位址遞增順序 | byte j |
|---|---|---|
| STD | `cot → cg → m → n → c_lo` | `W(m, n, 8·cg + c_lo, 8·cot + j)` |
| PW | `cot → cg → c_lo` | `W(0, 0, 8·cg + c_lo, 8·cot + j)` |
| DW | `cg → m → n` | `W_dw(m, n, 8·cg + j)` |

超出 Cin / Cout 的位置一律為 0。

### 4.3 輸出比對方式
TB 收到一筆輸出（`out_pixel`、`out_oc_base`、lane j、`out_lane_mask`）時，對應的 golden 位址為：
```
golden_index = out_pixel * COUT + out_oc_base + j     // only lanes with out_lane_mask[j] = 1
```
TB 應同時檢查每個輸出位置恰好被寫一次，且總數等於 `NUM_OUT`。

## 5. 測試矩陣（`test_cases.py`）
| 群組 | Case | 目的 |
|---|---|---|
| PDF 範例 | `pdf_std` / `pdf_dw` / `pdf_pw` | 5×5×4 → 8，pad 0 |
| 基準 | `base_std` / `base_dw` / `base_pw` | 8×8×8 → 8 |
| 跨列 | `narrow_*` | 3×7×5 → 3：OW < 8，pixel tile 跨輸出列；Cin / Cout 非 8 的倍數 |
| 多 group | `odd_ch_*` | 6×6×12 → 13：2 個 cg、不滿的 channel tile |
| 最大尺寸 | `max_*` | 16×16×32 → 32：位址與計數器邊界 |
| 最小尺寸 | `tiny_*` | 單一輸出 pixel；`tiny_dw` 為 1×1 輸入 + pad 1（周圍全為 padding） |
| 極值 | `extreme_*` | 只用 −128 / 127，乘積絕對值最大 |

連續多次 start（back-to-back）與執行中 reset 屬於 TB 情境，會在 P4 用上述 case 組合執行。
