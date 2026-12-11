# IdleVillager 詞彙表

本專案程式碼、測試與文件共用的核心詞彙。命名型別與測試時請使用這裡的詞。

## 來源階層

- **Workspace**：Herdr 中最上層的工作區，底下包含一個或多個 Tab。以來源提供的穩定 `WorkspaceID` 識別。
- **Tab**：Workspace 底下的分頁，底下包含一個或多個 Pane。以 `TabID` 識別，同名 Tab 仍以 ID 區分。
- **Pane**：Tab 內的一個分割窗格，是 Focus 的最終目標。以 `PaneID` 識別，`paneLabel` 只用於顯示。
- **Agent Session**：在某個 Pane 裡執行的一個 AI Agent 實例（例如一個 Claude Code Session），也是所有計數的單位。以 `AgentSessionID` 識別，它是 Session Store 的主鍵。

## 正規化狀態

每個 Agent Session 在任一時刻恰好屬於下列六種之一。

- **Working**：Agent 正在執行任務，或有可靠的進行中訊號。
- **Needs Approval**：Agent 在等人核准、回答或給權限，優先於 Idle。與 Idle 同時出現時結果為 Needs Approval，這是「互斥訊號衝突即 Unknown」的刻意例外，因為等核准的 Agent 本來就沒在動，兩個訊號並不真正互斥（見衝突描述）。
- **Done**：任務已完成，可能還沒被查看；Done 不等於 Idle。
- **Idle**：Session 存在但沒有活躍任務，只能由明確事件推導，不能由 CPU 低或久未輸出推導。
- **Error**：已確認任務失敗或異常。
- **Unknown**：訊號不足、無法對應或訊號互相衝突時的狀態，必須明確顯示而不是被隱藏。

- **狀態呈現對照表（State Presentation）**：每種正規化狀態的呈現事實（`StatePresentation`）：圖示（⚒ ✋ ✓ 💤 ! ?）、狀態短文字（繁體中文介面為幹活中、等核准、完成、閒置、錯誤、訊號不足；英文介面為 Working、Needs Approval、Done、Idle、Error、Unknown；同時作為無障礙文字）、英文名稱（Working 等，不隨介面語言改變，用於衝突描述）、選單列數量模式用的 SF Symbol 名稱（`hammer.fill`、`hand.raised.fill`、`checkmark`、`zzz`、`exclamationmark`、`questionmark`）與狀態色調。只定義在 `NormalizedState.presentation` 一處，Popover 清單、選單列摘要、少量角色模式與無障礙文字都從這裡讀取，捷徑為 `NormalizedState.icon`、`NormalizedState.shortText`、`NormalizedState.symbolName` 與 `NormalizedState.tint`。
- **狀態色調（StateTint）**：狀態在畫面上的輔助色語意（`StateTint`），例如 Popover 狀態膠囊的底色：Working 綠、Needs Approval 橘、Done 黃、Error 紅、Idle 與 Unknown 灰。對照只定義在狀態呈現對照表（`StatePresentation.tint`）。顏色只是輔助，狀態一定同時有圖示與文字；高對比模式下畫面改用主要前景色或實線框，不依賴色調。
- **等待原因（Waiting Reason）**：來源提供、說明 Agent Session 為何在等的可選極短 metadata（`AgentSession.waitingReason`），例如「等待執行指令核准」。可由快照或 `sessionStateChanged` 事件的 `waitingReason` 帶入；狀態變更事件會連同等待原因一起取代，事件沒帶時清空，避免舊原因留在新狀態上。只能是簡短狀態說明，不得包含對話內容、Prompt、指令全文、密碼或 API Key；來源給不出符合條件的短說明時為 nil。空白字串視為沒有。顯示在列的補充說明，但衝突描述優先。
- **State Normalizer**：把 Adapter 給的 `rawState` 與 `stateSource` 轉成上述六種狀態之一的純函式（`StateNormalizer`）。只有明確事件能得到非 Unknown 的狀態；`rawState` 的對應表只定義在 `StateNormalizer.rawStateTable` 一處。
- **衝突描述（Conflict Note）**：一個 Session 同時帶有多個互斥訊號（`rawState` 以 `|` 分隔，例如 `working|idle`）時，該 Session 為 Unknown，並附上只含正規化狀態名稱的說明（例如「訊號衝突：Working、Idle」），不含任何來源原始文字。唯一的例外是 Needs Approval 與 Idle 同時出現：不算衝突，結果為 Needs Approval，也不附衝突描述；其他組合（例如 Done 與 Idle）仍是衝突。

## 選單列摘要

- **選單列呈現（Menu Bar Presentation）**：選單列此刻要畫什麼，由 Core 一次決定的純值（`MenuBarPresentation`）。輸入 Store 快照、使用者設定（選單列模式、固定顯示 0 數量、Done 小計數）、提醒強調程度（`MenuBarAlertEmphasis`），以及品牌素材是否存在（`isBrandAssetAvailable`，由外部注入，寫法同 `BrandBody.resolve(agentKind:isAssetAvailable:)`）。輸出四件事：要畫的內容（`content`：斷線圖示 `.disconnected`、零 Agent 文字 `.zeroAgents`、數量列 `.counts` 或角色列 `.characters`）；每一格或每個角色是否強調（`isHighlighted`，規則只有 `MenuBarPresentation.isHighlighted(_:during:)` 一份）；完整的無障礙文字（`accessibilityText`，含 Agent 種類的顯示名稱，斷線與重連中用不同說法，隱藏狀態的說法依 Done 小計數的設定值決定）；以及產圖時是否使用 template 圖片（`usesTemplateImage`，角色列含品牌素材時為 false）。內部依序使用 `MenuBarCharacterMode` 與 `MenuBarSummary`，這兩個模型不對 App 公開。App 的 `MenuBarLabel`、`MenuBarCountsRow`、`MenuBarCharactersRow` 只依這個值排版與產圖，選單列預覽也重用同一個畫面。選單列文字與無障礙文字都不含任何 Session 名稱。
- **Menu Bar Summary**：由 Store 的計數與連線狀態推導出的純值摘要模型（`MenuBarSummary`），再由 `MenuBarSummaryFormatter` 轉成選單列文字，例如 `⚒ 3  ✋ 2  💤 1`。它是選單列呈現的內部實作，決定數量模式有哪些可見類別與是否有隱藏狀態；App 不直接使用。文字不含任何 Session 名稱。
- **摘要模式（Summary Mode）**：`normal`（顯示數量）、`disconnected`（斷線或重連中，只顯示斷線表示，不含任何數字）、`zeroAgents`（已連線但沒有 Agent Session，顯示「0 個 Agent」）。斷線模式的文字版為 `⚠ 斷線`；App 的選單列改畫選單列呈現 `.disconnected(symbolName:)` 帶的 SF Symbol（`exclamationmark.triangle`），零 Agent 模式畫 `.zeroAgents(text:)` 帶的文字。
- **隱藏狀態提示（Hidden States）**：Done、Error、Unknown 不在選單列預設數量中；任一大於 0 時摘要模型的 `hasHiddenStates` 為 true，選單列尾端加上小標記 `•`。開啟 Done 小計數後，Done 不再算作隱藏狀態，Error 與 Unknown 仍然算。
- **選單列模式（Menu Bar Mode）**：使用者在設定中選擇的選單列呈現方式（`MenuBarMode`），分為數量模式（`counts`，預設，顯示選單列標誌與各類別的 SF Symbol 和數量）與少量角色模式（`fewCharacters`）。
- **選單列標誌（Menu Bar Symbol）**：數量模式選單列最左邊的 16 pt IdleVillager 自有標誌（斗笠村民半身，`VillagerSymbolShape`）。它只是產品識別，不代表任何 Session 的狀態；各類別的狀態仍由後面的 SF Symbol 與數量表達。Popover 標題列使用同造型、細節較多的 24 pt「斗笠瞇眼臉」（`SleepyVillagerMarkShape`）。素材與來源登記見 `docs/07-brand-identity.md`。以前這個位置放的是 16 pt 的 Generic 小村民（舊稱「數量模式小村民」），但看起來是一顆實心圓，因此在 Issue #40 換掉。
- **少量角色模式（Few Characters Mode）**：Session 很少時，選單列改為每個 Session 顯示一個靜態小村民角色（16 pt，只畫本體，不播放動畫），後面接狀態圖示（⚒ ✋ ✓ 💤 ! ?），讓狀態不只靠角色或顏色辨識。角色依清單優先度排列，不含任何 Session 名稱。是否真的顯示角色由選單列呈現決定（內部使用純值模型 `MenuBarCharacterMode`），顯示角色時內容為 `.characters([MenuBarPresentation.CharacterCell])`，無障礙文字依序列出每個 Agent 的種類名稱與狀態，例如「Codex 等核准，Claude 幹活中」。
- **少量角色門檻（Few Characters Threshold）**：決定少量角色模式何時改回數量模式的 Session 數量（`fewCharactersThreshold`，預設 4，可注入）。Session 數量至少 1 個、**低於**門檻（嚴格小於，預設即最多 3 個）且已連線時才顯示角色；達到或超過門檻、沒有 Session、斷線或重連中時自動回到數量模式。
- **Done 小計數（Done Count）**：設定開啟後，選單列在 Idle 之後多顯示 `✓ n`，例如 `⚒ 3  ✋ 2  💤 1  ✓ 2`；數量為 0 時與其他類別一樣依「固定顯示 0 數量」決定是否顯示。

## 設定

- **App Settings**：使用者偏好設定的可觀察模型（`AppSettings`），包含「固定顯示 0 數量」（`alwaysShowZeroCounts`）、「顯示 Done 小計數」（`showDoneCount`），排序規則（`sortRule`）、動畫開關（`animationsEnabled`）、低干擾提醒（`lowDistractionAlerts`）、半透明背景（`translucentPopoverBackground`），以及選單列模式（`menuBarMode`）。模型只透過 `MenuBarPresentation(snapshot:settings:emphasis:isBrandAssetAvailable:)`、`SessionListModel(snapshot:settings:)` 與 `ApprovalAlertTracker.observe(needsApprovalCount:settings:now:)` 接收設定值，不自行讀取偏好儲存。
- **動畫開關（Animations Enabled）**：關閉後 Popover 角色只畫靜態姿勢，`CharacterPresentation` 的循環與過渡一律為 nil，效果等同系統 Reduce Motion。預設開。
- **低干擾提醒（Low-Distraction Alert）**：設定開啟時，待核准（Needs Approval）數量比上一次觀察**增加**，選單列短暫強調約 3 秒後恢復，不閃爍、不循環、不使用音效或系統通知。兩種模式的選單列都是預先畫好的圖片，因此都改為在產圖時以同一種圓角底色（`menuBarEmphasisBackground`）強調待核准項目：數量模式強調等核准那一格並把圖示與數量改粗體；少量角色模式強調待核准角色並把 ✋ 改粗體。哪一格或哪個角色要強調由選單列呈現決定，兩種模式共用 `MenuBarPresentation.isHighlighted(_:during:)` 這一份規則。底色只是額外提示，狀態仍由圖示表達。強調程度為 `MenuBarAlertEmphasis`（`none` 或 `emphasized`），由 `ApprovalAlertTracker.emphasis(at:)` 依同一個計時決定。數量減少或不變不觸發；設定關閉時永不觸發並清除進行中的強調；第一次觀察只記下基準數量。判斷由純值 `ApprovalAlertTracker` 負責（輸出 `alertUntil`，時間可注入），App 的 `MenuBarAlertModifier` 只負責計時與到期還原，強調程度以環境值交給 `MenuBarLabel`，再作為選單列呈現的輸入。預設開。
- **半透明背景（Translucent Popover Background）**：設定開啟後，Popover 清單改用半透明背景，透出模糊的桌面與後方視窗（`translucentPopoverBackground`，預設關，也就是維持原本的不透明外觀）。實際採用哪一種背景由純值 `PopoverBackgroundStyle.resolve(translucentEnabled:reduceTransparency:)` 決定，結果是 `opaque` 或 `translucent`：只有使用者開啟、而且系統「降低透明度」（Reduce Transparency）沒有開啟時才是 `translucent`。畫面透過 `AppSettings.popoverBackgroundStyle(reduceTransparency:)` 取得結果，不自行判斷。目前只有開關，沒有透明度滑桿；日後若加入滑桿，透明度會成為同一個判斷函式的另一個輸入。
- **選單列預覽（Menu Bar Preview）**：設定視窗頂部依目前設定即時畫出的選單列 label，直接重用選單列的畫面，不另寫排版或狀態判定。資料是固定的示範快照（`StoreSnapshot.menuBarPreview(for:)`，取自 `SessionSnapshot.demo`，經與 Session Store 相同的正規化與計數）：數量模式使用完整示範；少量角色模式只取低於少量角色門檻的前幾個 Session，讓預覽確實畫出角色而不是退回數量模式。預覽不做過期判定，也不代表使用者實際的 Agent。
- **Settings Store**：設定的鍵值儲存介面（`SettingsStore`）。正式環境用 `UserDefaultsSettingsStore`（macOS 標準使用者偏好），測試用 `InMemorySettingsStore`；設定改動即時寫入，`AppSettings` 初始化時從中讀回，因此重啟後保留。

## Popover 清單

- **Session List Model**：由 Store snapshot 推導出的 Popover 純值清單模型（`SessionListModel`），包含固定標題 `IdleVillager`、標題狀態文字（`headerStatusText`：已連線時為「N 個 Agent」，從未連上為「未連線」，斷線為「已斷線」，重連中為「重新連線中」，斷線時不含數字）、Workspace → Tab → 列的三層群組，以及底部資訊區。畫面只渲染它，不自行推論狀態或排序。
- **列（Row）**：清單中代表一個 Agent Session 的一列，以 `agentSessionID` 為 id，帶有 agentKind（`AgentKind`）、displayName、paneLabel、正規化狀態、狀態圖示（⚒ ✋ ✓ 💤 ! ?）、狀態短文字（幹活中、等核准、完成、閒置、錯誤、訊號不足）與可選的補充說明（`detail`）。補充說明的優先順序定義在 `SessionListModel.Row.detail(for:)`：有衝突描述時只顯示衝突描述（Unknown 必須說明自己為何是 Unknown），否則顯示等待原因，兩者都沒有時為 nil。圖示與狀態短文字都來自狀態呈現對照表（`NormalizedState.presentation`），Popover 清單、選單列的無障礙文字都使用它，不另寫「工作中」「未知」等別的說法。
- **清單優先度（Priority Order）**：Needs Approval > Error > Done > Working > Idle > Unknown，只定義在 `NormalizedState.priorityOrder`，名次為 `priorityRank`（數字越小越優先）。列依此排序；Tab 與 Workspace 群組依內含的最高優先度（`topState`）排序，所以急件所在的群組會浮到最上方。同優先度時依名稱（數字以數值比較）再依 ID 排序。
- **排序規則（Sort Rule）**：Popover 清單的排序方式（`SortRule`），由 `SessionListModel(snapshot:sortRule:)` 套用，預設 `priority`。`priority` 即上述清單優先度；`workspaceName` 讓 Workspace 與 Tab 依名稱排序（數字以數值比較，同名再依 ID），列仍依優先度；`fixed` 讓 Workspace、Tab、列都依穩定 ID 的字串順序排序，是來源順序的近似，不因狀態改變而移動。
- **清單排序鍵（List Order Key）**：排序一個項目所需的狀態、名稱與 ID（`ListOrderKey`）。列與選單列角色的鍵是自己的狀態、paneLabel 與 agentSessionID；Tab 與 Workspace 群組的鍵是 `topState`、群組名稱與群組 ID。比較規則只寫在 `ListOrderKey.precedes(_:_:by:)` 一處，Popover 清單與少量角色模式共用，因此兩者的順序必然一致。
- **來源描述（Source Description）**：Adapter 提供、給使用者看的來源名稱（`HerdrAdapter.sourceDescription`，用字集中在 `SourceDescription`）。Session Store 放進 `StoreSnapshot.sourceDescription`，Footer 的 `sourceName` 直接採用，清單模型不寫死來源。已在使用者環境驗證過 Herdr API 的 Adapter 回報「Herdr」（`SourceDescription.herdr`）；`FakeHerdrAdapter` 回報「示範資料」（`SourceDescription.demo`）。未驗證的實作不得回報「Herdr」，因此示範模式下 Footer 是「來源：示範資料 · 已連線」，不會出現「Herdr · 已連線」。來源名稱只出現在 Footer，不出現在標題或聚焦失敗訊息（`FocusFailure.message` 以「來源」中性稱呼）。
- **底部資訊區（Footer）**：Popover 底部的來源與連線資訊，包含來源描述、連線狀態文字（已連線、已斷線、重新連線中）與最後成功更新時間。
- **最後更新文字（Last Updated Text）**：`Footer.lastUpdatedText(now:)` 以注入的當下時間產生相對時間文字，例如「最後更新：3 分鐘前」；未滿 10 秒為「剛剛」，從未成功更新為「尚未成功更新」。
- **過期提示（Stale Notice）**：斷線或重連中、且曾成功更新過時，Footer 的 `staleNotice` 為「資料可能已過期，以上清單為最後一次成功更新的內容。」；已連線時為 nil。
- **空狀態（Empty State）**：清單沒有任何列時 `SessionListModel.emptyStateText` 的文字。已連線是零 Agent 狀態「目前沒有 Agent Session」，斷線或重連中是「未連線，沒有可顯示的 Session 資料」，兩者刻意不同；有列時為 nil。
- **Tab 收合**：使用者可收合 Tab 群組。收合狀態只存在記憶體中的 Popover 生命週期（`PopoverLifecycle.isCollapsed(_:)`、`toggleCollapsed(_:)`，以 `TabID` 識別），不在純值模型中；關閉再打開 Popover 時保留，重啟後不保留。
- **Popover 生命週期（Popover Lifecycle）**：代表「Popover 開著的期間」的可觀察物件（`PopoverLifecycle`），放在 Core，持有 `FocusCoordinator`。它負責四件事：目前是否可見（`isVisible`）、從可見變成不可見時的清理、點擊一列之後的流程，以及 Tab 收合。還沒收到任何可見性回報時視為不可見，角色的「是否可見」（`CharacterPresentation` 的 `isVisible`）只從這裡取得，沒有預設為可見的環境值。從可見變成不可見時，清除切換失敗提示與 hover 的列（`hoveredRow`），下次打開時不會殘留；不可見時的 hover 回報不採用。點擊一列時（`rowClicked(sessionID:paneID:)`）交給 `FocusCoordinator`，成功回傳 `closePopover` 要求關閉 Popover，失敗回傳 `keepOpen` 並透過 `focusFailure` 公開失敗提示。App 層只留兩個 AppKit adapter：`WindowVisibilityObserver` 回報視窗是否可見（`MenuBarExtra` 關閉時只把視窗藏起來，不會觸發 `onDisappear`），`ClickableRowArea` 回報點擊與 hover；畫面只轉交回報並依它的狀態繪製。不用「Session」命名，因為 Session 專指 Agent Session；不用「Presentation」，因為那是純值的命名。

## 小村民角色

- **Agent 種類（Agent Kind）**：`AgentKind` enum，值為 claude、codex、gemini、generic。由 Adapter 的 agentKind 原始字串以 `AgentKind(rawAgentKind:)` 對應，大小寫不敏感、底線與連字號視為相同（例如 `claude-code`、`openai-codex`、`codex-cli`、`gemini-cli`）；無法對應者為 generic。只收常見的明確值，不以 `anthropic`、`openai`、`google` 等廠商前綴猜測。
- **Character Presentation**：角色的播放計畫（`CharacterPresentation`），「角色該怎麼動」的判斷都在這裡。輸入正規化狀態、前一狀態、系統 Reduce Motion、使用者的動畫開關（`animationsEnabled`）、角色是否可見（`isVisible`；Popover 的角色取自 Popover 生命週期的 `PopoverLifecycle.isVisible`），以及 Agent 種類與品牌素材是否存在；輸出姿勢、圖層、品牌本體、循環動作與過渡。Reduce Motion 開啟、動畫關閉或角色不可見時，沒有循環也沒有過渡，只畫靜態姿勢。選單列的角色一律以動畫關閉建立，不播放動畫。畫面只把它翻譯成動畫，不自行推論狀態，也不自行定義動畫參數；App 層只負責記住前一狀態並交給它。
- **姿勢（Pose）**：每種正規化狀態恰好對應一種靜態姿勢（`CharacterPose`）：Working 幹活（`working`）、Needs Approval 舉手（`raisingHand`）、Done 交工（`delivering`）、Idle 躺平（`lyingDown`）、Error 警示（`alert`）、Unknown 疑惑（`puzzled`）。每種姿勢都有不依賴動畫的完整靜態版本。
- **圖層（Layers）**：角色分成本體（body）、手（hands）、腳（feet）、道具（prop）、表情（face）、特效（effect）六層（`CharacterLayers`）。每層以 SF Symbol 名稱或 SwiftUI Shape 描述（`CharacterLayer`），本體一定存在，其他層為 nil 表示該姿勢不畫。Error 與 Unknown 不使用旗子、星光等成功類圖像。
- **品牌本體（Brand Body）**：角色本體要畫成品牌標誌還是 Generic 小村民（`BrandBody`）。`.asset(name:)` 指向 App resource bundle 內的素材名稱（`claude-logo`、`codex-logo`、`gemini-logo`，對應只定義在 `BrandBody.assetName(for:)`），`.generic` 是圓形的 Generic 本體。由純函式 `BrandBody.resolve(agentKind:isAssetAvailable:)` 決定，結果放在 `CharacterPresentation.brandBody`。品牌本體只辨識 Agent 種類：以原色繪製，不隨狀態改色、不拉伸、不旋轉、不疊表情；狀態只由手、腳、道具與特效表現。素材放置規範見 `Sources/IdleVillagerApp/Resources/Brands/README.md`。
- **備援（Fallback）**：品牌素材不存在或無法載入時，角色本體自動改用 Generic 小村民，不顯示破圖。generic 種類一律是 Generic 本體。專案不附第三方品牌素材，因此目前所有角色都走備援。
- **角色細節（Character Detail）**：依角色尺寸決定要畫多少圖層（`CharacterDetail`）。18 pt 以下為 `bodyOnly`，只畫主標誌（本體）；更大為 `full`，畫全部圖層。
- **過渡（Transition）**：狀態轉換時可選的一次性過渡（`CharacterTransition`，放在 `CharacterPresentation.transition`）。Working 轉 Done 為 `celebrateOnce`（慶祝一次後維持交工姿勢）；其他狀態轉 Idle 為 `slowToIdle`（緩慢過渡）；其他轉換、沒有前一狀態（Session 第一次出現），或 Reduce Motion 開啟、動畫關閉、角色不可見時沒有過渡。過渡只是描述，動畫由 App 層實作。過渡的動畫參數為 `CharacterTransitionParameters`：`celebrateOnce` 約 0.5 秒跳起再落下一次；`slowToIdle` 約 0.8 秒從半透明淡入躺平姿勢，不跳。播放計畫一定給出合法的過渡參數（`CharacterPresentation.transitionParameters`）：沒有過渡時是 `CharacterTransitionParameters.noTransition`，不跳、不淡入、長度非零。App 層的過渡動畫必須一直套著，長度為 0 會讓 App 中止（#55）。
- **循環動作（Loop）**：姿勢持續播放的低干擾動作（`CharacterLoop`，放在 `CharacterPresentation.loop`），只描述節奏與幅度（`CharacterLoopParameters`：週期、實際在動的時間、位移比例、擺動角度），一個週期的關鍵影格由 `CharacterLoop.keyframes` 描述。幹活為 `workingBob`（每 1.6 秒平穩上下跳動並擺動）；舉手為 `raisedHandSway`（每 4 秒晃一次，其餘時間靜止；週期不小於 3 秒是「不閃爍」的量化定義）；躺平為 `idleZzz`（每 6 秒浮出一個 Zzz）。交工、警示、疑惑沒有循環：交工只在過渡時跳一次，Error 是靜態警示，Unknown 不需動畫。Reduce Motion 開啟、動畫關閉或角色不可見時也沒有循環。

## 其他

- **介面語言（UI Language）**：畫面文字使用的語言（`AppLanguage`），目前有英文（`en`）與繁體中文（`zh-Hant`）。App 啟動時由 `L10n.useSystemLanguage()` 依 macOS 偏好語言清單取第一個支援的語言，都不支援時用英文；不提供 App 內切換。所有給使用者看的文字都經 `L10n` 從 Core 資源 bundle 的 `<語言>.lproj/Localizable.strings` 取得，key 列在 `L10nKey`。呼叫 `useSystemLanguage()` 之前（例如自動化測試）一律是繁體中文；測試要用英文時以 `L10n.withStrings(_:_:)` 只在目前的 task 內切換。
- **isStale**：表示某個 Session 的資料已經不新鮮的旗標（`StoreSession.isStale`）。以該 Session 的 `updatedAt` 與上次成功讀取快照的時間兩者較晚者為基準，超過過期門檻（`staleThreshold`，預設 60 秒，可注入）時為 true；Adapter 回報斷線或重連中時，所有 Session 一律為 true。Store 在處理每個事件時重算，沒有事件時由 App 定期呼叫 `refreshStaleness()`。過期的列在狀態短文字後加上「（過期）」，例如「幹活中（過期）」，並帶 `isStale` 欄位。
- **重連同步（Reconnect Resync）**：Adapter 送出 `connectionChanged(.connected)` 時，Session Store 重新讀取一次完整快照，以補上斷線期間錯過的變更；讀取成功才轉為 connected 並更新最後成功更新時間，失敗則維持 disconnected、保留上次清單且全部過期。
- **事件訂閱優先、輪詢備援**：Adapter 取得變更的方式。來源支援事件訂閱時優先訂閱，否則由 Adapter 內部輪詢並合成同樣的事件；選擇與輪詢間隔都封裝在 Adapter 內，Store 以上不感知差異。
- **Focus**：使用者點擊一列後，把來源對應視窗帶到前景並聚焦到指定 Pane 的動作；結果是成功，或帶明確原因的失敗。尚未驗證的 Fake Adapter 不得回報成功：`FakeHerdrAdapter` 預設失敗原因是 `FocusFailureReason.demoMode`，`FocusFailure.message` 與 Popover 頂部文字都是「示範模式無法切回」，Popover 保持開啟。測試要模擬真實成功或其他失敗時，必須明確傳入 `FocusResult`。
- **Focus Coordinator**：處理 Focus 流程的可觀察物件（`FocusCoordinator`）。以列的 `AgentSessionID` 與 `PaneID`（不用清單索引）先向 Session Store 的 snapshot 確認目標仍存在且 Pane 相符；不存在就不呼叫 Adapter，直接回傳「目標已不存在」；存在才呼叫 Adapter 的 focus。結果為 `FocusOutcome`（成功，或帶 `FocusFailure` 的失敗）。`FocusFailure.message` 是使用者可讀原因；`FocusFailure.bannerText` 是 Popover 頂部顯示的完整文字（一般失敗為「無法切回：」加上原因，示範模式就是「示範模式無法切回」）。最近一次失敗公開在 `lastFailure`，成功時清空；`lastFailure` 只由它擁有。Popover 生命週期持有它，決定何時呼叫 `focus` 與何時清除失敗提示（Popover 關閉時，或使用者按下提示的關閉按鈕時），畫面透過 `PopoverLifecycle.focusFailure` 取得失敗提示，不直接呼叫 `clearFailure()`。
- **Adapter**：把外部資料來源（目前是 Herdr）轉成本專案資料模型的元件，介面為 `HerdrAdapter` protocol；`HerdrSocketAdapter` 是真實實作，`FakeHerdrAdapter` 是記憶體內的實作。App 預設使用真實實作，只有設定環境變數 `IDLEVILLAGER_DEMO=1` 時才改用 Fake Adapter 的示範快照；連不上 Herdr 時顯示斷線，不改用示範資料。

## Herdr 整合

- **Herdr Socket Adapter**：真實的 Herdr Adapter（`HerdrSocketAdapter`），透過 Herdr 的本機 Unix domain socket（預設 `~/.config/herdr/herdr.sock`，可用環境變數 `IDLEVILLAGER_HERDR_SOCKET` 改路徑）以一行一個 JSON 的協定取得資料。依據是 `docs/adr/0002-herdr-socket-api.md` 記錄的實測結果，因此來源描述回報「Herdr」。只請求 metadata，不呼叫 `agent.read`、`pane.read`、`agent.prompt`、`pane.send_*` 等會接觸終端內容或送入文字的方法；日誌只記事件種類、連線狀態與 ID。
- **請求連線（Request Connection）**：每次請求（`ping`、`session.snapshot`、`agent.get`、`agent.focus`）各開一條短連線，送一行、讀一行就關閉。
- **訂閱連線（Subscription Connection）**：專門接收事件的長連線。送出 `events.subscribe` 並收到 `subscription_started` 後，這條連線上不再送任何請求（Herdr 會因此關閉連線）。訂閱內容由純函式 `HerdrSubscriptionPlan.subscriptions(agentPaneIDs:)` 決定：全部生命週期事件，加上每個已知 Agent Pane 各一項 `pane.agent_status_changed`；刻意不訂閱帶終端內容的 `pane.output_matched`。Agent Pane 集合改變時開一條新的訂閱連線，成功後才關閉舊的。
- **對帳快照（Reconcile Snapshot）**：Adapter 重新取一次 `session.snapshot` 並與上一份比對，由純函式 `HerdrSnapshotDiff.events(from:to:)` 合成事件：消失的送 `sessionRemoved`，新出現的送 `sessionAdded`，metadata（Workspace、Tab、Pane、名稱）改變的以 `sessionAdded` 整筆取代，其餘一律送 `sessionStateChanged`（狀態沒變也送，讓 `updatedAt` 更新，Store 才不會把仍存在的 Session 判為過期）。每 30 秒一次，收到生命週期事件或訂閱連線中斷時立即執行；訂閱連線中斷期間它就是輪詢備援。
- **退避（Backoff）**：重新訂閱與斷線後重試的等待秒數（`HerdrBackoff`）：1、2、4、8、16，之後固定 30；成功後回到 1。
- **伺服器重啟（Server Restart）**：`herdr server stop` 會連同 pane 裡的 Agent 一起結束，重啟後 Agent 是新的程序，`terminal_id` 全部換新。因為 `AgentSessionID` 取 `terminal_id`，重連後對帳快照會把舊 Session 全部移除、新 Session 全部加入，清單整批換新是預期行為，不是 bug。停止期間 App 顯示斷線，不顯示零個 Agent。
- **快照對應（Snapshot Mapping）**：把 Herdr 快照轉成 `AgentSession` 的純函式（`HerdrSnapshotMapper`）。只有 `agents[]` 會成為 Agent Session；`AgentSessionID` 取 `terminal_id`；Workspace 與 Tab 名稱取 `label`；`paneLabel` 取 Agent 的 `title`、Pane 的 `label`，都沒有時用 Pane ID；顯示名稱取 `terminal_title_stripped`，沒有時用 Agent 種類；`rawState` 原樣保留 `agent_status`；`stateSource` 為 `explicitEvent`；`updatedAt` 是收到資料的時間（來源沒有時間戳記）；`waitingReason` 為 nil。
- **連線狀態回報**：請求成功為 connected；socket 不存在或連線被拒為 disconnected；曾經連上後發生其他失敗（逾時、意外關閉）為 reconnecting。從斷線或重連中恢復時送 `connectionChanged(.connected)`，觸發 Store 的重連同步。
- **Terminal Activator**：把執行 Herdr 客戶端的終端機 App 帶到 macOS 前景的介面（`TerminalActivator`）。Core 以 `HerdrClientProcessLocator` 用 `sysctl` 找出執行檔名為 `herdr`、第一個參數不是 `server` 的程序，並列出它往上的父程序鏈；App 的 `AppKitTerminalActivator` 沿鏈找到第一個有 bundle identifier 的 App（本機為 Ghostty）並啟用。Core 因此不依賴 AppKit。聚焦流程為 `agent.get` 確認目標存在（`agent_not_found` 回「目標已不存在」）、`agent.focus` 並確認 `focused` 為 true、最後帶到前景（失敗回「未能把來源視窗帶到前景」）；socket 連不上回「來源已斷線」。
- **Seam**：可以在不改動呼叫端的情況下替換實作的介面接縫。本專案的測試 seam 包含 `HerdrAdapter`（所有 Session 資料都透過 Fake Adapter 餵入）、`UsageProvider`（各來源的用量資料皆透過此介面注入）、`UsageFileSource`（本機用量檔案列舉與位元組讀取）、`AgyCommandRunner`（`agy` 子程序執行）與 `SettingsStore`（偏好儲存以記憶體內實作替換）。

## 目前用量（Usage）

- **目前用量（Current Usage）**：帳號或模型群組層級的額度使用狀況，包含 5 小時已用 %、週已用 %、對應重置時間與今日累計 token。用量**不是**單一 Session 或 Pane 層級（多個 Session 共用同一個 5 小時額度）；每列 Session 最多附帶「該 Session 今日 token」，第一版不顯示成本金額。
- **用量來源識別碼（Usage Provider ID）**：`UsageProviderID` enum，值為 `claude`（Claude Code）、`agy`（Antigravity CLI）與 `codex`（Codex），固定排序為 Claude Code、agy、Codex（`displayOrder`）。與 Herdr 的 `AgentKind` 分離，因為 `agy` 涵蓋多組模型配額，不與單一 Agent 種類一對一對應。
- **已用百分比（Usage Percent）**：全 App 統一使用的用量百分比純值（`UsagePercent`，範圍 0.0–100.0，`rounded` 為四捨五入整數）。來源若回傳剩餘比例（例如 `agy` 的 `remaining_fraction`），必須在進入 Core 時即以 `UsagePercent.fromRemainingFraction(_:)` 轉換成已用 %，避免剩餘與已用混用。
- **額度窗口（Quota Window）**：單一時間窗口（5 小時或週）的純值模型（`QuotaWindow`），包含 `usedPercent` 與可選的 `resetsAt`。`resetsAt` 為 nil 代表「無 reset 資訊」（例如尚未使用、剩餘 100% 時來源不給 `reset_time`），這是正常狀態，不是錯誤。
- **Token 統計（Token Usage）**：單一範圍（今日累計或單一 Session）的純值 token 計數（`TokenUsage`），拆分為 `inputTokens`、`outputTokens`、`cacheCreationTokens`、`cacheReadTokens` 與總計 `totalTokens`，不含成本金額。
- **用量狀態（Usage Status）**：單一用量面向的狀態型別（`UsageStatus`），分為 `ok`、`unknown(reason:)`（來源存在但訊號不足、未登入或無本機快照）與 `unavailable(reason:)`（找不到 CLI、指令逾時、API Key 模式不支援或非預期錯誤）。訊號不足或失敗時一律顯示明確原因，不以 0% 或過期舊數字代替；`reason` 不得包含對話內容、Prompt、密碼或 API Key。
- **額度 % 狀態（Quota Status）**：`UsageSnapshot.quotaStatus`（型別 `UsageStatus`），專指 5 小時與週額度百分比是否成功取得。只有未過期且 `quotaStatus` 為 `.ok`（`UsageEntry.isFreshQuotaOK`）的項目，才會參與選單列最急 5 小時百分比的挑選。
- **Token 統計狀態（Token Status）**：`UsageSnapshot.tokenStatus`（型別 `UsageStatus`），專指今日累計與各 Session 的 token 統計是否成功取得。與 `quotaStatus` 分離後，即使額度 % 缺資料（例如 Claude Code 與 Codex 尚未取得 5h／週 %），只要 `tokenStatus` 為 `.ok`（`UsageEntry.isFreshTokenOK`），Popover 仍照常顯示今日 token 且 `sessionTodayTokens(for:)` 可正常查詢；只有兩者皆非 `.ok` 時才整列顯示 Unknown。
- **用量快照（Usage Snapshot）**：單一來源（加上可選 `modelGroup`）在某一時刻的純值快照（`UsageSnapshot`），包含 `provider`、`modelGroup`、`fiveHour`、`weekly`、`todayTokens`、`sessionTokens`、`updatedAt`、`quotaStatus` 與 `tokenStatus`。穩定識別碼 `id` 由 `provider` 與 `modelGroup` 組成。
- **Usage Provider**：單一用量來源的外部邊界 protocol（`UsageProvider`，與 `HerdrAdapter` 平行），每個來源一個實作（`ClaudeUsageProvider`、`AgyUsageProvider`、`CodexUsageProvider`，皆位於 Core）。實作透過 `UsageFileSource` 或 `AgyCommandRunner` adapter 讀取本機檔案或 CLI subprocess 並轉成 `[UsageSnapshot]`，不直接呼叫 `FileManager` 或 `Process`，也不負責排程輪詢；排程輪詢由 App 層控制（預設 5 分鐘，可設 1–15 分鐘）。
- **用量檔案來源（Usage File Source）**：隔離本機用量檔案目錄列舉與位元組區段讀取的介面（`UsageFileSource` protocol，搭配 `UsageFileEntry` 與 `UsageFileFilter`）。正式環境由 App 層的 `FileSystemUsageFileSource` 實作，測試以記憶體實作替換；Core 內的 `ClaudeUsageProvider` 與 `CodexUsageProvider` 共用一份位元組位移增量快取，皆透過此介面讀取 JSONL，不直接呼叫 `FileManager` 或 `FileHandle`。
- **用量彙整（Usage Aggregator）**：Core 內的純函式與彙整結果（`UsageAggregator`、`UsageEntry`、`UsageAggregateSnapshot`）。負責依 `UsageAggregator.isStale(_:at:staleThreshold:)` 判定過期（沿用 `SessionStore` 的嚴格大於語意，預設過期門檻為 10 分鐘）、依固定順序排序去重、在並行呼叫多個 `UsageProvider` 時隔離個別來源錯誤、略過已停用來源，並從未過期且 `ok` 的項目中選出 5 小時已用 % 最高者（`mostUrgentFiveHour`）供選單列摘要使用（選單列用量摘要預設關閉）。
