# Changelog

IdleVillager 的所有重要變更都記錄在這個檔案。

格式依循 [Keep a Changelog](https://keepachangelog.com/zh-TW/1.1.0/)，版號依循 [Semantic Versioning](https://semver.org/lang/zh-TW/)。版號規則與發版步驟見 `docs/09-release-process.md`。

## [Unreleased]

### Added
- Codex 用量顯示額度百分比：從 rollout 紀錄的 `rate_limits` 讀取，依窗口長度顯示 5 小時、週或 30 天（free 方案）已用 % 與重置日期，不需讀取任何憑證。
- 清單（Popover）新增獨立的「用量」區段，整合三個真實本機來源，並依來源與模型群組顯示 5 小時已用百分比與重置倒數、週已用百分比與重置日期、今日 token 數與最後更新時間：
  - **Claude Code**：讀取 `~/.claude/projects/**/*.jsonl` 統計今日累計 token 與每 Session 今日 token（不讀取對話內容或憑證），並新增免憑證的 statusline 包裝腳本（固定放置於 `~/Library/Application Support/IdleVillager/`），經使用者於首次啟動或「設定 → 用量」明確同意後備份 `~/.claude/settings.json` 並只更新 `statusLine.command`，讀取 5 小時與週已用百分比及重置時間，且隨時可一鍵還原原 `statusLine` 設定。
  - **agy（Antigravity CLI）**：透過 `agy usage --json` 讀取 Gemini 與 Claude / GPT 兩組模型的 5 小時與週額度百分比及重置時間，未登入、API Key 模式或找不到指令時標示原因。
  - **Codex**：讀取 `~/.codex/sessions/**/rollout-*.jsonl` 的 `token_count` 事件統計今日累計 token 與每 Session 今日 token（不讀取 `~/.codex/auth.json` 或對話內容）；5 小時／週額度百分比尚未整合前顯示「額度未知」與原因，同時照常顯示今日 token。
- 選單列新增可選的「用量摘要」，只顯示額度狀態正常且未過期來源中最急（5 小時已用百分比最高）的單一百分比並附完整無障礙說明，不擠佔 Agent 狀態計數；預設關閉，可在設定視窗開啟並即時預覽。
- 設定視窗新增「用量」區段，提供用量總開關、選單列摘要開關、Claude Code／agy／Codex 個別來源開關，以及 1 至 15 分鐘（預設 5 分鐘）的更新間隔；變更立即生效並於重啟後保留。

### Changed
- 用量區從主清單（Popover）移出，改為貼附在主面板旁的獨立側邊面板，不再佔用 Session 列表空間；開啟或關閉主面板時自動同步顯示與隱藏，依主面板在所在螢幕中線的位置自動向左右展開並夾取在螢幕可見範圍內，沿用清單背景材質，且在用量總開關關閉時不顯示。
- 設定視窗改為 macOS 標準上方分頁，依序分為「一般」（選單列預覽、選單列、清單與提醒）、「用量」與「外觀」三個分頁，各分頁內容皆完整可見，不再因高度不足而被擠出畫面。

## [0.3.4] - 2026-11-20

### Changed
- 切換介面語言時，清單的 Tab 收合狀態會保留，不再全部展開。
- README 重新改寫：開頭改從「切到別的視窗就看不到 Herdr 裡各個 Agent 的狀況」這個情境講起，功能說明整理成先看數量、再看是誰、點一下回去三個步驟。中英文兩份一起更新。
- README 的圖片全部重拍：最上方改成一段會自動播放的示範動圖，另外新增一張清單的截圖。畫面裡同時看得到工作中、等待核准、完成與閒置的 Agent。
- README 開頭的標語直接說明 IdleVillager 是 Herdr 的 plugin，並附上 Herdr 官網的連結。中英文兩份一起更新。
- README 新增「Settings」段落：說明設定視窗怎麼打開，逐項列出 8 個選項的作用與預設值，並附上設定視窗的截圖。中英文兩份一起更新，各用自己語言的截圖。

## [0.3.3] - 2026-11-14

### Fixed
- 清單打開過之後，只要有 Agent 的狀態改變（例如從工作中變成等待核准），App 可能整個當掉並從選單列消失。動畫開或關都可能發生，v0.3.2 特別頻繁。現在不會當掉了。

## [0.3.2] - 2026-11-13

### Fixed
- 打開過一次清單之後，App 會持續佔用約 25% 的 CPU：清單關閉後視窗只是被藏起來，角色動畫仍在背景一直播放。現在清單關閉時會停止角色動畫，再打開時恢復。
- 切換失敗的提示在關閉清單後不會消失，下次打開清單時還會看到舊的提示。現在清單關閉時會清除提示。
- 滑鼠移到清單的某一列上時，游標沒有變成手指形狀。現在可以點的列會顯示手指游標，滑鼠移開或清單關閉時自動換回箭頭。
- 清單開著時 App 持續佔用約 5% 到 35% 的 CPU（依角色數量而定）。角色的循環動畫改由系統的 Core Animation 播放，清單開著時 CPU 降到接近 0%，動畫看起來和原本一樣。

## [0.3.1] - 2026-11-11

### Changed
- 清單底部重新排版：「設定…」與「結束 IdleVillager」按鈕稍微放大並移到上方，來源、版號與更新時間等文字統一放在下方，兩者之間加上分隔線，按鈕上下也多留了空間，比較好點。

## [0.3.0] - 2026-11-11

### Added
- 設定視窗的「外觀」區段新增「語言」選項，可以在 English 與繁體中文之間切換。切換後選單列、清單與設定視窗立即換成新語言，重開 App 後保留。

### Changed
- 介面語言預設改為英文，不再跟隨 macOS 的偏好語言。原本因為系統是繁體中文而看到中文介面的使用者，更新後會看到英文，請到設定視窗的「外觀」區段把「Language」改成「繁體中文」。

## [0.2.1] - 2026-11-10

### Fixed
- 開啟「清單使用半透明背景」後清單仍然不透明：SwiftUI 在選單列視窗裡另外畫了一層不透明的底色，蓋住了模糊效果，現在半透明時會把它藏起來。
- 半透明背景下 footer 的「設定…」與「結束 IdleVillager」按鈕在亮色桌面上太白：footer 改墊一層較濃的底色。

## [0.2.0] - 2026-11-10

### Added
- 介面支援英文。App 跟隨 macOS 的偏好語言：第一個支援的語言是繁體中文時顯示繁體中文（與先前相同），是英文時顯示英文；兩者都不是時以英文顯示。選單列、Popover 清單、狀態名稱、設定視窗、錯誤與連線訊息都已翻譯。目前沒有 App 內的語言切換，可在 macOS「系統設定」的「語言與地區」為 IdleVillager 個別指定語言。
- 選單列展開的清單可改用半透明背景，透出模糊的桌面與後方視窗。在設定視窗的「外觀」區段開啟，預設關閉（維持原本的不透明外觀），切換後立即生效，重開 App 後保留。系統開啟「降低透明度」時一律維持不透明。

### Changed
- README 預設改為英文，繁體中文版移到 `README.zh-TW.md`；兩份檔案頂端都有語言切換連結。

## [0.1.1] - 2026-11-09

### Added
- Popover 底部顯示目前的 App 版號（例如 `v0.1.0`）；以 `swift run` 執行的開發版顯示「開發版」。

## [0.1.0] - 2026-11-09

第一個可安裝的版本。

### Added
- 選單列狀態摘要：以數量顯示幹活中、等待核准、閒置等狀態，狀態圖示使用 SF Symbol，並可切換為「少量角色」模式。
- Popover 清單：依 Workspace、Tab、Pane 分組列出所有 Agent Session，點一下就切回對應的 Herdr Pane，並把終端機 App 帶到前景。
- 六種正規化狀態（Working、Needs Approval、Done、Idle、Error、Unknown）與計數規則；訊號不足時顯示 Unknown，Herdr 斷線時顯示斷線而不是零。
- Herdr socket adapter：透過 `~/.config/herdr/herdr.sock` 讀取 Session metadata，已在 Herdr 0.9.5 實機驗證。
- 角色與動畫：幹活、舉手、躺平、交工四種動作，支援 Reduce Motion 與靜態備援。
- 設定視窗：選單列模式、排序、是否顯示 0 數量與完成數、動畫開關、低干擾提醒，並附選單列即時預覽。
- IdleVillager 自有選單列標誌，取代看起來像實心圓的 Generic 村民。
- Herdr plugin：執行 `herdr plugin install Lewsiafat/IdleVillager` 即可在本機建置並安裝 App，不會被 Gatekeeper 擋下；安裝、更新完成與 Herdr server 啟動時會自動開啟 App。
- `distribution/make-app.sh`：把 SwiftPM 建置產物打包成 `IdleVillager.app`。
- 發佈方式研究文件 `docs/08-distribution.md`。

### Fixed
- Popover 最後一列被裁切：清單高度改依實際內容計算。
- 打包成 `.app` 後找不到資源 bundle 時會閃退：改用 `ResourceBundleLocator` 依序查找 `Contents/Resources` 等位置，找不到時改畫 Generic 角色。
- 更新 plugin 後同時出現兩個 App：啟動前會先結束其他路徑的舊版 App。

[Unreleased]: https://github.com/Lewsiafat/IdleVillager/compare/v0.3.3...HEAD
[0.3.3]: https://github.com/Lewsiafat/IdleVillager/compare/v0.3.2...v0.3.3
[0.3.2]: https://github.com/Lewsiafat/IdleVillager/compare/v0.3.1...v0.3.2
[0.3.1]: https://github.com/Lewsiafat/IdleVillager/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/Lewsiafat/IdleVillager/compare/v0.2.1...v0.3.0
[0.2.1]: https://github.com/Lewsiafat/IdleVillager/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/Lewsiafat/IdleVillager/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/Lewsiafat/IdleVillager/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/Lewsiafat/IdleVillager/releases/tag/v0.1.0
