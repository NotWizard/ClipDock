# Changelog

## 1.3.2

这次更新改进了快捷面板的鼠标操作、唤起和连续搜索，同时减少了加载资料库与回贴大图时的内存占用。

- 单击卡片立即选中，保留双击粘贴和按住修饰键多选。
- 拖入顶部分类时，直接读取当前拖动的单张卡片标识，缩短等待时间。
- 快捷面板在目标位置淡入，减少重复的焦点请求和界面刷新。
- 继续输入搜索词时，在上一次匹配结果中缩小范围。回删、替换条件或资料变化时重新查询。
- 主清单和备份完全一致时只解码一次。减少回贴图片和拖出原始内容时的临时拷贝。

## 1.3.1

这次更新集中改善了搜索、选卡和粘贴时的等待。

- 搜索时先按来源、类型和日期缩小范围，移动选中项时复用当前匹配位置。
- 复制纯文本后立即唤起面板，会先读取新内容再选择第一张卡片。暂停记录和隐私过滤继续生效。
- 缩短确认粘贴后的退场动画，保留恢复原输入焦点和防止重复粘贴的检查。
- 减少长队列读取、隐藏面板滚动、图片转换和透明背景绘制的重复工作。
- 历史达到上限时减少重复写盘，沿用原资料库格式、主清单和备份机制。

## 1.3.0

- 在快捷面板或管理窗口右键卡片，选择「固定到 → 创建 Pinboard」即可新建分类并放入该卡片。保存失败时可保留输入重试。用加号创建空分类仍然可用。
- 重复复制同一份内容时，直接将已有历史提到顶部，省去图片预览转换和重复的磁盘写入。
- 打开比当前应用更新的资料库或备份时，自动保护原文件，避免旧版误用备份覆盖资料。
- 暂停记录和定时恢复时，管理窗口与菜单栏图标同步显示当前状态。
- 新增 macOS 自动回归。发布工具现在用应用内置公钥核验安装包，确保已安装的客户端能够验证更新。

## 1.2.9

- Protect individually pinned entries from history limits, and apply retention changes immediately, on startup, and when pins or Pinboards return content to ordinary history.
- Restrict delete, pin and move actions to the current visible selection; reject stale Pinboard identifiers.
- Resume recording without backfilling clipboard content copied during a manual or timed pause.
- Preserve unreadable, damaged or newer-format libraries, recover valid backups, and show a native recovery notice.
- Commit destructive changes before removing payloads, roll back failed saves, and prevent quit or installation from discarding unsaved changes.
- Remove discarded duplicate captures and reclaim confirmed orphan directories while preserving backup references, recovery files and non-library folders.
- Migrate legacy shortcuts once, preserving valid user choices and disabled actions.
- Keep queue contents, counts and reorder indices aligned with live records; consume a queued item only after successful delivery.
- Resolve standalone previews from current data, and close deleted previews instead of copying stale content.
- Index Chinese and English screenshots with a shared accurate Vision configuration for warm-up and recognition.
- Keep horizontal cards stable across opening, focus restoration and Return; declare the native drag type so cards can be dropped onto Pinboards.
- Add isolated storage, capture, OCR, queue delivery and native preview regressions. Keep the persistent signing identity from 1.2.8.

## 1.2.8

- Replace per-build ad-hoc signatures in releases with one persistent, self-signed code-signing identity; keep the certificate and bundle identifier in the application's designated requirement across versions.
- Pin the public certificate in source, keep its private key outside the repository, and refuse release packaging when the matching identity is unavailable.
- Verify that different versions satisfy the same identity requirement while ad-hoc impersonation, another bundle identifier and modified resources are rejected.
- The first transition to this signing identity requires Accessibility authorization again. This free signing method does not provide Apple Developer ID certification or notarization.

## 1.2.7

- Close the clipboard panel with its dismissal animation before restoring the original application and sending paste input.
- Promote the used history item after delivery so the current card does not jump ahead while the panel is closing; the next invocation starts with the pasted item.
- Report unavailable direct-paste permissions or focus explicitly, cancel changed-clipboard transactions, and prevent repeated commits from pasting twice.
- Add an isolated native receiver check that verifies text at the original caret rather than treating a clipboard write as successful delivery.

## 1.2.6

- Fix mouse clicks on the collapsed search icon being intercepted by the focused native text editor. The first click now expands search while preserving native editing and input-method behavior.
- Exercise search through real native window mouse events, including the first click after reopening the clipboard panel.

## 1.2.5

- Replace the flat app icon with model-generated layered cards in a tactile dock, packaged at native macOS icon sizes.
- Derive matching folded-card menu-bar template marks with distinct recording and paused variants.
- Simplify About by removing the editable update-repository field and Apply button; release checking stays configured by the app.

## 1.2.4

- Anchor the clipboard panel to the full display frame and show it above the Dock, including when the Dock is on a screen edge.
- Move the native overflow menu to the toolbar's trailing edge while preserving the centered search and Pinboard group.

## 1.2.3

- Download updates inside ClipDock with byte progress and cancellation, using Sparkle 2.10.0.
- Verify Ed25519-signed update feeds and archives before extraction, then offer Install and Relaunch.
- Keep About, the update window and the manager reminder in sync while downloading or preparing an update.
- Preserve clipboard data and preferences through installation; retry failed downloads without replacing the working app.
- Generate signed appcast.xml alongside every release archive and include Sparkle license notices.

## 1.2.2

- Fix the quick panel's search icon so one click expands and focuses the native search editor, including after opening with the global shortcut.
- Replace the first-run checklist with an optional three-step Chinese guide covering clipboard use, shortcuts, optional direct-paste permission, and privacy settings. Replay it from “使用指南…”.
- Promote an existing history entry after a successful copy or paste, without duplicating it; preserve multi-item selection order and manual Pinboard order.
- Keep the recently used card visible when reopening the panel, and strengthen light-mode onboarding text contrast.

## 1.2.1

- Derive card-header colors from the entire source app icon, using color coverage with modest saturation weighting instead of favoring center pixels.
- Combine nearby hues so gradients and red colors crossing the hue boundary remain one color family.
- Keep monochrome app icons neutral gray and ignore tiny colored badges; preserve source hue and saturation when brightening headers.
- Add regression checks for whole-icon coverage, monochrome icons, small badges, transparency, hue boundaries and readable header contrast.

## 1.2.0

- Rename the app to ClipDock, with original clipboard-and-dock artwork and separate normal/paused menu-bar marks.
- Brighter source-derived card headers with dark, readable text; stronger center weighting keeps multi-color app icons recognizable.
- Add manual GitHub Release checks in Settings → About and native menus.
- Check automatically every 24 hours while the app runs; remember the interval across relaunch and check overdue updates after wake.
- Show a small update window and a persistent update entry at the bottom of the manager sidebar. Download opens the release page for manual installation.
- Cache available updates and avoid repeated automatic prompts for the same version. Explain offline, rate-limit, invalid-release, and missing-release responses.
- Keep existing clipboard history, preferences, shortcuts and native panel interactions compatible with earlier Trove installations.
