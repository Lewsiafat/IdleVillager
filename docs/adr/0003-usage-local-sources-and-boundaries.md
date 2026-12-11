# ADR 0003：目前用量的本機資料來源優先、分層邊界與純值模型

- 狀態：已採用
- 日期：2026-12-10
- 相關議題：#63（EPIC：顯示目前用量）、#64（Spec）、#65（Usage 資料模型與 Provider 介面）

## 背景

IdleVillager 計畫新增 Claude Code、agy（Antigravity CLI）與 Codex 三個來源的「目前用量」顯示。三個工具各自保存用量的方式不同（本機 JSONL 統計、本機額度快取檔、CLI subprocess 輸出），且部分工具在磁碟上存有 OAuth token 或 API Key，同時本機紀錄檔也常與對話文字混在同一個 JSONL 檔案裡。

若沒有在實作三個來源與 UI 之前先把資料模型、轉換規則、過期語意與權限邊界定下來，後續四個平行開發任務（Claude Code、agy、Codex、UI）容易各自發明不同的百分比方向、錯誤表示或輪詢邏輯，甚至不小心在 App 層碰觸敏感憑證或對話內容。

## 決策

1. **資料來源採「本機 CLI subprocess／本機檔案優先」，不由 App 讀取憑證**：
   - 各來源優先透過既有 CLI subprocess（例如 `agy usage --json`、`codex app-server --stdio`）或本機用量快取／紀錄檔取得資料。
   - App 層不得自行讀取 OAuth token（例如 `~/.codex/auth.json`）或 API Key 去呼叫外部 API。
   - 讀取本機 JSONL（例如 Claude Code 專案紀錄、Codex rollout 檔）時，讀取器只能解析用量相關欄位（`usage`、`token_count` 與識別用 metadata），不得讀取、留存或記錄對話內容、Prompt、指令輸出、密碼或 API Key。
2. **用量屬於帳號／模型群組層級，不歸屬單一 Session／Pane**：
   - 多個 Session 共用同一個 5 小時與週額度，因此 `UsageSnapshot` 以 `provider`（`UsageProviderID`）加上可選的 `modelGroup` 識別，不綁定到單一 `AgentSessionID`。
   - `UsageSnapshot.sessionTokens` 僅作為選配欄位，供 Popover 在單一 Session 列附帶「該 Session 今日 token」。
   - 第一版只顯示百分比、重置時間與 token 數，不包含成本金額欄位。
3. **模組分層與 `UsageProvider` 介面（與 `HerdrAdapter` 平行）**：
   - `IdleVillagerCore` 定義純值 `UsageSnapshot`、`UsageProvider` protocol、`UsageEntry`、`UsageAggregateSnapshot`、`UsageAggregator`，以及各來源 Provider（`ClaudeUsageProvider`、`AgyUsageProvider`、`CodexUsageProvider`）、共用的位元組位移增量快取與 I/O 介面（`UsageFileSource`、`AgyCommandRunner`）。
   - 檔案系統與子程序 I/O 一律由 adapter 負責，adapter 位於 Core 定義的 interface（例如 `UsageFileSource`、`AgyCommandRunner`）後面；Core 不直接呼叫 `FileManager`、`FileHandle` 或 `Process`。
   - App 層提供真實的 I/O adapter（`FileSystemUsageFileSource`、`ProcessAgyCommandRunner`）並負責排程輪詢（預設 5 分鐘，允許範圍 1–15 分鐘）；畫面層只渲染 `UsageAggregateSnapshot`，不自行推論百分比、重置或過期狀態。
4. **百分比全 App 統一為「已用 %」**：
   - 以專用純值型別 `UsagePercent`（0.0–100.0）表示已用百分比。
   - 來源若回傳剩餘比例（例如 agy 的 `remaining_fraction`），必須在進入 Core 時即透過 `UsagePercent.fromRemainingFraction(_:)` 轉換，避免已用與剩餘在下游混用。
5. **缺少重置時間不是錯誤**：
   - `QuotaWindow.resetsAt` 為可選值；當來源未提供重置時間（例如尚未使用、剩餘 100% 時沒有 `reset_time`），視為「無 reset 資訊」，快照仍維持 `.ok`，不歸類為錯誤或 Unknown。
6. **不猜測、不顯示過期舊數字、單一來源故障隔離**：
   - 未登入、無本機快照、找不到 CLI 或解析失敗時，回傳 `.unknown(reason:)` 或 `.unavailable(reason:)` 並附簡短非敏感原因，不以 0% 或上次舊數字代替。
   - 過期判定沿用 `SessionStore` 的 `isStale` 語意（`now - updatedAt > staleThreshold`，預設過期門檻 10 分鐘，即預設 5 分鐘輪詢間隔的 2 倍）。
   - 選單列用量摘要預設關閉；開啟時由 Core 的 `mostUrgentFiveHour` 選出未過期且 `.ok` 的項目中 5 小時已用 % 最高者，全部過期或 Unknown 時回傳 `nil`。
   - `UsageAggregator.collect` 在並行查詢多個 `UsageProvider` 時隔離個別來源拋出的錯誤，並略過未啟用的來源，確保任一來源缺失不影響其他來源。

## 後果

- Claude Code、agy、Codex 與 UI 四個後續任務可以平行開發，直接共用穩定的 `UsageSnapshot`、`UsageProvider` 與 `UsageAggregator` 介面，無需反覆修改 Core 型別。
- 測試與 UI 預覽可透過實作 `UsageProvider` 注入假資料，完全不依賴真實 CLI 或本機檔案。
- 因為 App 不自行讀取 OAuth token，若某個工具（例如 Codex）在特定環境下沒有可用的本機快照或 CLI 回傳，該來源會誠實顯示 Unknown 並附上原因，而不是繞過邊界去讀憑證。
