# 專案執行守則（Reconfigurable Conv Accelerator）

本檔為本專案的工作規範，所有協作者（含 Claude）必須遵守。

## 1. 語言
- **溝通**：與使用者一律以中文交流。
- **文件**：`docs/` 內的規劃與說明文件以中文撰寫。
- **程式碼**：Verilog / SystemVerilog 程式碼一律**純英文**（模組名、訊號名、註解、`$display` 字串皆英文）；Python 等腳本亦同。
- **檔名**：所有檔案與目錄名稱一律英文（文件內容可為中文）。

## 2. 工作流程
1. 任何實作開始前，先閱讀規格（`background.pdf`）與既有程式，撰寫**規劃文件**（架構、技術細節、實作方式、驗證方式）。
2. 規劃文件經使用者**審閱並明確接受**後，才可開始實作。
3. 實作依階段進行；每個階段完成後由使用者確認驗證結果，才能合併。
4. 規劃有變動時，先更新規劃文件並取得同意，再修改實作。

## 3. Git 分支模型
| 分支 | 用途 | 來源 | 合併去向 |
|---|---|---|---|
| `main` | 穩定版本，只接收「大階段」成果 | — | — |
| `dev` | 整合分支 | `main` | `main`（僅大階段完成時） |
| `plan/<topic>` | 規劃專用 | `dev` | `dev`（所有細節確定後） |
| `feature/<phase>` | 各實作階段 | `dev` | `dev`（完成且確認無誤後） |

- **長期分支只有 `main` 與 `dev`**；`plan/*`、`feature/*` 皆為短期分支，merge 後由使用者在 GitHub 上刪除。
- **大階段**：多個不同功能完成，或由規劃轉為實作。只有大階段完成時，才將 `dev` 合併進 `main`。

### 3.1 分支生命週期（每個規劃 / 實作階段都依此順序）
1. 同步：`git fetch --prune`，切到 `dev` 並 `git pull --ff-only`。
2. **先建分支**：從 `dev` 建立 `plan/<topic>` 或 `feature/<phase>`。
3. **立即上傳**：在做任何修改之前先 `git push -u origin <branch>`，讓 GitHub 知道新分支已建立。
4. 實作：在該分支上 commit，並隨進度 push。
5. 完成且使用者確認無誤後，**開 PR**（→ `dev`；大階段再開 `dev` → `main`）。
6. 使用者在 GitHub 上 **merge 並刪除分支**。
7. 收尾：Claude `git fetch --prune`、切回 `dev` 並 `git pull --ff-only`，刪除本機的該分支（`git branch -d <branch>`），確保本機與遠端都只剩 `main` 與 `dev`。

### 3.2 PR 與 commit 規則
- **合併一律透過 GitHub Pull Request**：Claude 負責 push 分支並開啟 PR（`plan/*`、`feature/*` → `dev`；`dev` → `main`），**由使用者自行在 GitHub 上點擊 Merge**。Claude 不得自行合併 PR、不得在本機合併後 push 到 `dev` / `main`、不得開啟 auto-merge。
- PR 說明需列出：本階段內容、驗證結果（含使用者回報的截圖結論）、**工作站同步清單**（見 §4）、後續事項。
- 不得改寫已 push 的歷史（rebase / force push / reset）。
- Commit message 使用英文，格式 `<type>: <summary>`（type：`docs` / `feat` / `fix` / `test` / `refactor` / `chore`）。

## 4. 驗證與回報
- RTL 模擬在使用者的工作站以 VCS 執行（`01_rtl/run_rtl.sh`），使用者**只能以截圖回報**結果（工作站無法複製貼上）。
- 因此 testbench 輸出必須精簡、一眼可判讀：
  - 每個 test case 一行：`PASS` / `FAIL`、mismatch 數、cycle 數。
  - FAIL 時最多列出前 3 筆 mismatch（位置、期望值、實際值）。
  - 最後一行為總結 banner（例如 `ALL 12 TESTS PASSED` / `3 OF 12 TESTS FAILED`）。
  - 避免逐 cycle 的大量 log；除錯 log 需以 plusarg 開關（預設關閉）。
- Python golden model 可在本機執行驗證。
- **測試向量在工作站產生，不 commit 進 repo**（`00_sim/golden_data/` 列於 `.gitignore`）：以 `00_sim/gen_golden.sh` 產生，產生器印出的 `DATA CHECKSUM` 用來確認工作站與開發端的資料一致。
- **工作站同步**：工作站沒有 git，使用者以腳本把本機的資料夾**整個上傳**到工作站。因此：
  - 每個階段的 PR 說明與 Claude 的回報都必須附上「**工作站同步清單**」：
    1. **上傳**：需要上傳的資料夾（通常是 `00_sim/`、`01_rtl/`，工作站上保持相同的目錄結構）。
    2. **刪除**：該階段刪除、搬移或改名的檔案。整個資料夾上傳不會刪除工作站上的舊檔，而 `run_rtl.sh` 會編譯 `rtl/`、`tb/` 下所有檔案，舊檔留著可能造成同名 module 衝突，所以要明確列出工作站上需刪除的路徑；沒有則寫「無」。
  - 不需上傳：`docs/`、`CLAUDE.md`、`README.md`、`background.pdf`、`.git*` 設定檔，以及 `00_sim/golden_data/`（在工作站產生）。
  - **工作站的互動 shell 是 csh / tcsh**：給使用者的指令必須相容 csh（例如合併 stderr 用 `|&`，不可用 `2>&1`；不可用 bash 專屬語法）。`.sh` 腳本內部以 `bash` 執行，不受影響。
  - 所有要上傳的檔案必須是 LF 換行（`.gitattributes` 已強制），否則 Linux 上的 `.sh` 會出現 `$'\r': command not found`。
- **腳本職責分離**：`00_sim/gen_golden.sh` 只產生測資；`01_rtl/run_rtl.sh` 只做 RTL 編譯 / 模擬 / 波形；`02_syn/run_syn.sh` 只做合成；`02_syn/run_gls.sh` 只做 gate-level 模擬；`03_apr/run_apr.sh` 只做 APR；不混入其他工作。

## 5. RTL 撰寫規範
- RTL 使用 Verilog-2001 可合成寫法（`.v`）；testbench 使用 SystemVerilog（`.sv`）。
- 檔案開頭 `` `default_nettype none ``，結尾 `` `default_nettype wire ``。
- 一個檔案一個 module，檔名 = module 名；名稱用 `snake_case`，參數 / `localparam` 用大寫。
- ANSI port 宣告；時序邏輯使用 nonblocking（`<=`），組合邏輯使用 `always @(*)` 並給完整預設值。
- 禁止 latch；RTL 內禁止 `initial`、`#delay`。
- 單一時脈 `clk`、非同步低態重置 `rst_n`。
- 目標為 ADFP TSMC 16nm 的 DC 合成與 APR：以**最小面積、最高頻率**為優先，避免不必要的 enable、多餘暫存器、位址路徑上的乘法 / 除法。
- SRAM 一律透過 wrapper（`sram_sp_wrapper`）實例化；行為模型只放在 `01_rtl/sim_model/`，不進入合成。

## 6. 目錄結構
```
00_sim/          Python golden model 與測試向量
01_rtl/rtl/      可合成 RTL
01_rtl/tb/       testbench
01_rtl/sim_model/ SRAM 等行為模型（僅模擬）
02_syn/          Design Compiler 腳本與報告
03_apr/          APR 腳本與報告
docs/            規劃與說明文件（中文）
```

## 7. 參考文件
- 規格：`background.pdf`
- 架構規劃：`docs/architecture_plan.md`
- 晶片層級（IO、pad、合成 / APR 流程）規劃：`docs/chip_io_plan.md`
- APR 規劃：`docs/apr_plan.md`
