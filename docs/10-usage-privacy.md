# 10 — 用量顯示隱私與安全審查規範

## 結論摘要

本文件規範 `IdleVillager` 顯示 AI Agent 目前用量（涵蓋 Claude Code、agy 與 Codex 三個來源）時的隱私邊界與安全審查標準。所有用量讀取器（Usage Reader）一律遵守「只讀用量欄位」原則：只讀取與顯示額度百分比（5 小時已用百分比、週已用百分比）、重設時間（reset time）與今日 token 數，絕不讀取、儲存、記錄或顯示對話內容、Prompt、指令全文、密碼、API Key 或 OAuth token。

本文件同時作為 EPIC #63 下三個來源實作任務（Story 2：Claude Code、Story 3：agy、Story 4：Codex）的共同驗收條件。任何涉及用量讀取的 Pull Request 在 code review 時，必須逐項勾選本文末尾的「共同驗收清單」，未通過者不得合併。

> **本機實測與決議（#69）**：截至 2026-12-10 在 Mac 本機檢查，Claude Code 的 `~/.claude.json` 中並不存在 `cachedUsageUtilization`，`~/.claude/` 下亦不存在 `statusline.jsonl`。經確認採用免憑證的 statusline 包裝腳本方案（對應 Issue #69）：Claude Code v2.1.80 起在 statusline 指令的 stdin JSON 提供 `rate_limits.five_hour` 與 `rate_limits.seven_day`（含 `used_percentage` 與 `resets_at`）；須經使用者明確同意後，才備份 `~/.claude/settings.json` 並將 `statusLine.command` 改為固定位於 `~/Library/Application Support/IdleVillager/` 的包裝腳本，由腳本只寫入額度快照檔並原樣轉發原 statusLine 指令，全程不讀取 OAuth token 或系統鑰匙圈（macOS Keychain）。

---

## 適用範圍與背景

本規範對應 GitHub Issue #66（EPIC #63「IdleVillager 顯示目前用量」第一波規格審查），並延續 `CLAUDE.md` 的硬性規則：

- `IdleVillager` 僅在本機運作，無帳號系統與雲端同步。
- 訊號不足、未登入或無可用資料時一律顯示 `Unknown`，不得顯示 `0%` 或沿用過期數字。
- 選單列用量摘要預設關閉；第一版僅顯示 token 數與已用百分比，不顯示成本金額；輪詢更新間隔預設為 5 分鐘（可設定 1 至 15 分鐘）。

### 專有名詞說明

- **JSONL（JSON Lines）**：每一行都是一個獨立 JSON 物件的純文字檔案格式，常見於對話紀錄與事件日誌。
- **Subprocess（子程序）**：由 `IdleVillager` 啟動外部指令列工具（例如 `agy` 或 `codex`）並讀取其標準輸出的執行方式。
- **OAuth token**：代表使用者登入授權的存取憑證，可用來以使用者身分呼叫遠端 API，屬於高度敏感資料。
- **Snapshot（快照）**：程式在記憶體或本機快取中保存的某個時間點資料複本。
- **Rollout 檔**：Codex 執行工作階段時寫入本機的 JSONL 事件紀錄檔，內含對話與系統事件。

---

## 一、各來源允許讀取範圍

以下表格僅列出三個來源允許接觸的檔案、指令與欄位名稱；各來源的本機實測觀察與實作邊界說明列於表格下方。

| 來源 | 允許讀取的檔案或指令 | 允許解析的欄位 | 5h／週 % 取得方式 |
| --- | --- | --- | --- |
| Claude Code | `~/.claude/projects/<project>/*.jsonl` | `timestamp`、`sessionId`（或 `session_id`）、`message.model`、`message.usage` | 本機檔案僅供統計 token，不含 5h／週 % |
| Claude Code | `~/Library/Application Support/IdleVillager/claude-usage-snapshot.json`（由使用者同意啟用的包裝腳本寫入） | `updated_at`、`five_hour`（`used_percentage`、`resets_at`）、`seven_day`（`used_percentage`、`resets_at`） | 經 statusline 包裝腳本自 Claude Code stdin 的 `rate_limits` 取得，不碰憑證 |
| Claude Code | `~/.claude/settings.json`（僅偵測與經使用者同意後啟用／還原） | 僅 `statusLine` 欄位（啟用時先備份原檔並保留其餘所有欄位） | 用於偵測既有 `statusLine`、掛載與還原包裝腳本 |
| Claude Code | `~/.claude.json`（僅在目標鍵存在時） | `cachedUsageUtilization` | 本機實測目前無此鍵，暫不使用 |
| agy | Subprocess：`agy usage --json` | `status`、`command.data.groups[].name`、`command.data.groups[].description`、`command.data.groups[].buckets[]` | 由 `remaining_fraction` 換算為已用百分比 |
| Codex | `~/.codex/sessions/**/rollout-*.jsonl` | 僅 `payload.type == "token_count"` 事件的 `timestamp`、`info` 的 token 欄位，以及 `rate_limits.primary`／`rate_limits.secondary` 的 `used_percent`、`window_minutes`、`resets_at` | 額度直接取自 rollout，不需 `codex app-server`，App 不讀 `~/.codex/auth.json` |

### 1. Claude Code

1. **對話紀錄檔（`~/.claude/projects/**/*.jsonl`）**
   - 本機實測確認該目錄包含大量 JSONL 檔案，每行除了用量資訊外，也包含 `content`、`message.content`、`lastPrompt`、`toolUseResult`、`wireToolInputs`、`cwd`、`gitBranch`、`accountUuid`、`organizationUuid` 等高敏感欄位。
   - 讀取器在逐行解析時，只允許解碼下列最小欄位集合，其餘欄位必須在解碼階段直接忽略，不得進入資料模型：
     - `timestamp`：用於判斷是否屬於今日用量。
     - `sessionId`（或 `session_id`）：僅用於在必要時加總單一 Session 的今日 token。
     - `message.model`：用於區分模型群組。
     - `message.usage`：實測包含 `input_tokens`、`output_tokens`、`cache_creation_input_tokens`、`cache_read_input_tokens`、`cache_creation.ephemeral_5m_input_tokens`、`cache_creation.ephemeral_1h_input_tokens`、`output_tokens_details.thinking_tokens`。
   - 嚴禁使用會把整行原始字串寫入錯誤日誌的除錯方式。當某一行 JSON 解析失敗時，只可記錄檔案雜湊或行號與錯誤型別，不可輸出該行內容。

2. **Statusline 額度快照檔與 `settings.json` 的 `statusLine` 欄位（Issue #69）**
   - **快照檔（`~/Library/Application Support/IdleVillager/claude-usage-snapshot.json`）**：由固定放置於 Application Support 的包裝腳本（`claude-statusline-wrapper.sh`）以原子寫入產生。包裝腳本讀取 Claude Code 傳入 statusline 的 stdin JSON 時，只允許擷取 `rate_limits.five_hour` 與 `rate_limits.seven_day` 內的 `used_percentage`（0–100）與 `resets_at`（Unix 秒），加上寫入時間 `updated_at` 存成快照檔，**嚴禁記錄 stdin 的其他任何欄位**（例如工作目錄、模型對話、成本或帳號識別碼）。
   - **`~/.claude/settings.json`**：安裝與建置階段（`distribution/make-app.sh`）只做唯讀偵測，絕不修改此檔。唯有在 App 首次啟動或「設定 → 用量」經使用者明確同意後，才先於 `~/Library/Application Support/IdleVillager/` 建立原檔備份，並僅更新 `statusLine.command` 指向包裝腳本，保留 `settings.json` 中其他所有欄位原樣；原本的 `statusLine` 設定記錄於同目錄的 `claude-statusline-config.json`，供包裝腳本原樣轉發 stdin，並供使用者隨時按「還原 Claude statusline」放回原設定（或移除）。
   - **過期與重置處理**：快照檔不存在時 `quotaStatus` 為 `Unknown` 並提示可在設定啟用；已過 `resets_at` 的視窗視為無資料；超過過期門檻未更新時標為過期並清空額度數值，不顯示舊數字。
   - **歷史觀察（`~/.claude.json`）**：2026-12-10 檢查本機 `~/.claude.json` 並未發現 `cachedUsageUtilization`（亦無 `five_hour` 或 `seven_day` 鍵）；同目錄的 `stats-cache.json` 僅記錄歷史累計統計，不含 5 小時與週額度百分比。

### 2. agy（Antigravity CLI）

1. **唯一允許來源**
   - 僅允許以 subprocess 執行 `agy usage --json`，不讀取任何本機設定檔、憑證檔或 token。
2. **允許解析的欄位**
   - 根據本機實測 `agy usage --json` 輸出結構，僅允許解析：
     - 頂層 `status`（確認指令是否成功）。
     - `command.data.groups[]` 中的 `name`（例如 `Gemini Models`、`Claude and GPT models`）與 `description`。
     - `command.data.groups[].buckets[]` 中的 `id`、`name`、`description`、`window`（實測值為 `"5h"` 與 `"weekly"`）、`remaining_fraction`（浮點數或整數，範圍 0 至 1）與 `reset_time`（ISO 8601 UTC 字串，例如 `2026-12-14T08:00:54Z`）。
   - `remaining_fraction` 進入 `IdleVillagerCore` 後必須立刻換算為統一的「已用百分比」（公式為 `(1 - remaining_fraction) * 100`）。
   - 本機實測發現部分群組的 bucket 可能缺少 `reset_time` 欄位，解析器須將 `reset_time` 視為可選欄位，缺少時不得猜測或補造時間。
3. **明確忽略的欄位**
   - 不得讀取、快取或記錄輸出中的 `conversation_id`、`response` 純文字內容，以及任何不在上述白名單內的頂層欄位。

### 3. Codex

1. **工作階段紀錄檔（`~/.codex/sessions/**/rollout-*.jsonl`）**
   - 僅允許解析 `payload.type == "token_count"` 的事件，取得其中的時間戳記與 token 計數、額度相關數值。
   - Rollout 檔內含完整使用者輸入與代理輸出，所有非 `token_count` 事件必須在讀取當下直接略過，不得寫入記憶體快取、snapshot 或日誌。
   - **本機實測備註**：本機 `~/.codex/sessions/` 目前僅有一份 2025 年 6 月的舊版 rollout 檔，內容未含 `token_count` 事件。在 Story 4 開始實作前，須於新版 `codex-cli`（本機已安裝 `0.155.1`）產生新的工作階段後，實測確認 `token_count` 事件的實際欄位名稱，且實測時不得記錄對話內容。
2. **額度百分比來源（#75，已實作：讀 rollout 的 `rate_limits`）**
   - 2026-12-10 以 `codex-cli` 0.175.0 實測：每筆 `token_count` 事件都附帶 `rate_limits`，`primary`／`secondary` 各含 `used_percent`、`window_minutes`、`resets_at`。App 取所有 rollout 中最新一筆，依 `window_minutes` 對應：`300` 為 5 小時、`10080` 為週、`43200` 為 30 天（free 方案），其他長度略過；已過 `resets_at` 的窗口不顯示舊數字。
   - 白名單解碼只讀上述三個欄位，`plan_type`、`limit_id`、`credits`、帳號相關欄位一律略過；格式異常時只放棄額度，不影響 token 統計。
   - 以下 `codex app-server` 研究保留作為備案，目前不使用。
   - **#75 研究結論（尚未實作）**：可啟動 `codex app-server --stdio` 並以 JSON-RPC 依序呼叫 `initialize`、`initialized` 與 `account/rateLimits/read` 取得額度資訊，不需讀取 `~/.codex/auth.json`。解析回應時須依 `windowDurationMins` 判斷窗口種類（`300` 為 5 小時窗口、`10080` 為週窗口），並在白名單解碼階段明確略過 `accountId` 等帳號識別欄位。在 #75 實作完成前，Codex 的 5 小時與週額度百分比維持為 `Unknown`（不影響今日 token 顯示）。
   - **嚴禁 `IdleVillager` 開啟或讀取 `~/.codex/auth.json`**。本次審查亦完全未開啟該檔案。

---

## 二、明確禁止事項

以下行為在所有用量讀取器、資料模型、測試工具、除錯日誌與 UI 元件中一律禁止：

1. **禁止讀取、儲存或顯示敏感內容**
   - 不得讀取或保留任何對話內容（例如 `message.content`、`content`）、使用者 Prompt（例如 `lastPrompt`）、工具輸入與輸出全文（例如 `toolUseResult`、`wireToolInputs`）、終端指令全文。
   - 不得讀取、解析、傳遞或顯示任何密碼、API Key、OAuth token、Session cookie 或 macOS Keychain 憑證項目。
   - 不得開啟 `~/.codex/auth.json`、`~/.claude/.credentials.lock` 或其他任何憑證檔案。
2. **禁止非用量欄位外洩至日誌、快照或錯誤訊息**
   - Claude 的 JSONL 與 Codex 的 rollout 檔都混有對話內容，讀取器必須以白名單（allowlist）方式反序列化（例如在 Swift 中只為允許的用量欄位定義 `Decodable` 屬性），禁止把整行原始 JSON 或原始檔案內容寫入日誌（`os.Logger`、`print`、檔案 log）或 snapshot。
   - 解析失敗時的錯誤訊息只可包含來源名稱、檔案識別資訊與錯誤型別，不可附上造成失敗的原始 JSON 片段。
3. **禁止未經討論自行升級權限或改讀憑證**
   - 若實作過程中發現免憑證路徑無法取得 5 小時或週已用百分比，必須立即停止該部分的實作並另開討論，不得自行決定改讀 OAuth token、`~/.codex/auth.json` 或呼叫需要擷取第三方工具憑證的遠端 API。
4. **禁止在測試資源（Fixtures）中放入真實對話或憑證**
   - 單元測試使用的範例 JSONL 與 JSON 檔必須為人工合成或徹底去識別化的最小用量樣本，不得直接複製本機真實的 `~/.claude/projects/*.jsonl` 或 `~/.codex/sessions/**/rollout-*.jsonl`。

---

## 三、待討論項目（阻斷讀取憑證前的決策點）

根據本機實測結果，以下兩個項目目前尚未確認免憑證的 5 小時與週已用百分比來源，列為待討論事項，須在 Story 2 與 Story 4 實作前由專案維護者決定：

1. **Claude Code 的 5 小時與週已用百分比來源（已定案，見 #69）**
   - **決議**：採用免憑證的本機 statusline 包裝腳本方案。包裝腳本固定放在 `~/Library/Application Support/IdleVillager/claude-statusline-wrapper.sh`，經使用者在 App 內明確同意後備份 `~/.claude/settings.json` 並僅修改 `statusLine.command`，只將 `rate_limits` 的 `used_percentage` 與 `resets_at` 加上寫入時間存成同目錄快照檔，再把同一份 stdin 原樣交給使用者原本的 `statusLine` 指令；設定頁提供隨時還原按鈕。全程不讀取任何憑證或對話內容。

2. **Codex 的額度來源（#75 已實作，改讀 rollout 的 `rate_limits`；`codex app-server` 為備案）**
   - **現況**：已於 #75 研究確認可透過 `codex app-server --stdio` 以 JSON-RPC 依序送出 `initialize`、`initialized`、`account/rateLimits/read` 取得額度，不需讀取 `~/.codex/auth.json`；需依 `windowDurationMins` 判斷 5 小時（`300`）或週（`10080`）窗口，並於解碼時略過 `accountId`。
   - **決議**：rollout 的 `token_count` 事件已附帶 `rate_limits`，直接解析即可，不需啟動 `codex app-server`；全程不存取 `~/.codex/auth.json`。

---

## 四、共同驗收清單（Code Review 檢查表）

所有與用量讀取相關的 PR（特別是 Story 2、Story 3、Story 4）在送出審查與合併前，審查者須逐項核對以下清單：

### 讀取範圍檢查

- [ ] **Claude Code**：讀取 `~/.claude/projects/**/*.jsonl` 時，解碼模型（`Decodable`）僅定義 `timestamp`、`sessionId`／`session_id`、`message.model` 與 `message.usage` 內允許的數值欄位，未定義任何 `content`、`prompt`、`toolUseResult` 等欄位。
- [ ] **Claude Code**：讀取 `~/Library/Application Support/IdleVillager/claude-usage-snapshot.json` 時，解碼模型僅定義 `updated_at`、`five_hour`（`used_percentage`、`resets_at`）與 `seven_day`（`used_percentage`、`resets_at`）；包裝腳本不得記錄 stdin 的其他欄位；修改 `~/.claude/settings.json` 前須先經使用者同意並備份原檔，只改動 `statusLine` 並保留其他所有欄位。
- [ ] **agy**：僅透過 subprocess 執行 `agy usage --json`，且只解析 `status` 與 `command.data.groups[].buckets[]` 內的允許欄位；未保留 `conversation_id` 與 `response` 原文，也未讀取任何憑證檔。
- [ ] **agy**：`remaining_fraction` 進入 `IdleVillagerCore` 即轉換為「已用百分比」，`reset_time` 缺漏時妥善處理為無倒數／`Unknown`。
- [ ] **Codex**：讀取 `~/.codex/sessions/**/rollout-*.jsonl` 時，僅處理 `payload.type == "token_count"` 事件，其餘事件完全略過。
- [ ] **Codex**：額度只從 `token_count.rate_limits` 白名單解碼 `used_percent`、`window_minutes`、`resets_at`，程式碼中完全沒有出現存取 `~/.codex/auth.json` 的路徑或邏輯。

### 隱私與防外洩檢查

- [ ] 程式碼中完全沒有存取 API Key、OAuth token、密碼、macOS Keychain 或任何第三方憑證檔案的邏輯（除非經過另案討論並更新本規範）。
- [ ] 所有日誌輸出（`Logger`、`print`、錯誤訊息）與 snapshot／快取資料結構中，均不包含原始 JSONL 行內容、對話文字、Prompt 或指令全文。
- [ ] 單元測試的 fixture 皆為合成或去識別化的最小用量資料，不含任何真實對話紀錄或敏感識別碼。
- [ ] 任一來源缺少檔案、指令不存在或欄位不足時，系統依規則顯示 `Unknown` 並標註原因，不猜測數值，也不影響其他兩個來源的正常顯示。
- [ ] 若實作過程發現必須讀取憑證才能取得 5 小時或週已用百分比，已停止該部分實作並另開討論，而非自行決定。

## Mac 實機驗證紀錄（2026-12-11，#82）

環境：macOS（Darwin 27.2）、Xcode 27.2、開發版 App（`swift build` 後直接執行）。

| 來源 | 已驗證 | 結果 |
| --- | --- | --- |
| Claude Code 今日 token | 本機 3091 個 JSONL 檔實測 | App 算出的今日總 token 與另以 Python 獨立統計的結果一致 |
| Claude Code 5 小時／週 % | 尚未驗證 | 需在 App 同意啟用 statusline 包裝腳本，並等 Claude Code Session 收到回應後，與 `/usage` 對照 |
| agy | `agy` 1.5.27 實跑 `agy usage --json` | 正常與未登入兩種輸出格式皆與解析器一致；使用者確認面板顯示 Gemini 與 Claude / GPT 兩組 |
| Codex 今日 token | `codex-cli` 0.175.0（ChatGPT 登入）實跑一次請求 | 面板顯示今日 token；數字含快取讀取，因此大於 Codex 畫面上的「tokens used」 |
| Codex 額度 | 同上，free 方案 | rollout 的 `rate_limits` 只有 30 天窗口（`window_minutes` 43200），已用 1% 時面板顯示「30 天 1%」進度條 |

尚未完成的對照：App 顯示的百分比尚未與官方 `/usage` 或網頁 dashboard 逐項比對；Codex 的 5 小時與週窗口需要付費方案才能實測。
