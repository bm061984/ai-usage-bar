# AI Usage Bar

A native macOS menu bar app that shows how much of your Codex and Grok subscription quotas you have used and when they reset. Both providers start disabled and can be enabled independently.

## Getting started

1. You need macOS 13 or later and Apple Command Line Tools. Run `xcode-select --install` if needed.
2. Install the CLI for each service you want to use. Sign in with `codex login` using your ChatGPT account or with `grok login`. Sign-in happens in the CLI.
3. Run `make run` from the project directory to install the app in `~/Applications` and open it. When upgrading, quit the previous version from its menu first.
4. Open **AI → Settings** and enable your providers under **Subscriptions**. Your selection persists across launches. Grok appears only when the app can find an executable Grok CLI. If the Codex CLI is missing, the main menu shows an installation prompt.

The main menu shows four metrics for each provider: weekly quota remaining and its reset time, how much you can still spend today alongside the original daily plan (both as percentages of the full weekly quota), the percentage of today's budget remaining, and the number of banked manual resets. The daily plan identifies weekdays and weekends and shows the configured rate on weekends. A dash (`—`) indicates an unknown value or a percentage that cannot be calculated because the daily budget is zero.

Below each subscription summary, a chart shows cumulative usage as a percentage of the weekly quota. The orange line distributes 100% across scheduled hours using the configured weekend budget. The blue line shows readings collected since upgrading the app. It persists across launches and starts over when the provider reports a new reset time. The most recent reading time appears above the chart. Straight segments connect consecutive readings, including across pauses in sampling.

Each Codex account has its own weekly chart and daily usage baseline. After switching accounts in the Codex CLI, choose **Refresh** or wait for the next automatic reading. If you switch back while the weekly window is still open, readings resume from that account's saved history. The app hashes the account email and the account ID from the quota response. Older readings with no account association are omitted from charts. When the App Server omits the email or account ID, the app shows current quota and hides usage history and daily budget remaining.

### Settings

**Settings → Quota connection → Codex / Grok** selects the quota subprocess route independently for each provider: **System route**, **Direct**, or **Custom proxy…** (an HTTP/HTTPS proxy URL without credentials). Changes persist and request a fresh reading for enabled providers. A reading already in progress on the old route is discarded and retried. These settings affect quota checks only.

- **Language:** English or Russian, applied immediately. Until you choose a language, the app uses the first supported language in macOS preferences, with English as the fallback.
- **Launch at Login:** Enabled on first launch of the installed app. The app uses macOS login items to launch when you sign in. If macOS requires approval, the menu links to System Settings. Turning the setting off persists across launches. Login launch is unavailable in builds run from `build/`.
- **Weekend budget:** By default, Saturday and Sunday each receive 30% of a weekday's budget, leaving more quota for weekdays. The available rates are 0%, 30%, 50%, and 100%.

**Manual-reset plans** can be enabled separately for Codex and Grok in Settings once the provider has a fresh weekly reading. It allocates the remaining quota across scheduled hours until the manual reset target 84 hours after activation, or until an earlier scheduled reset. Starting with a full quota and equal scheduled hours in each half, that is about twice the usual pace. The menu shows the target separately from the provider's scheduled reset. Perform the reset yourself. If the scheduled weekly reset comes first, its new window still targets the 84-hour mark. After a manual reset, the plan allocates the new quota through the end of the mode or an earlier scheduled reset. If you miss the original target, the menu marks it as passed. Codex plans are scoped to the account. Grok CLI does not report account identity or banked resets, so its plan is stored per provider and does not confirm that a manual reset is available. Both plans survive app restarts and switch off independently 168 hours after activation. You can turn it off sooner.

The app allocates quota through the next reset using 09:00–22:00 local time or the schedule saved by an earlier version. The schedule controls have been removed from the menu. Daily usage is counted by local calendar day.

Under **Settings → Menu bar display**, choose what each provider badge shows. The drop-down menu keeps the same metrics in every mode.

- **Weekly only** (default, `W` / `Н`) shows the percentage of weekly quota used, even when a short quota window is also available. A tilde (`~`) marks a previous reading.
- **Daily only** (`D` / `Д`) shows the percentage of the local calendar day's budget remaining. The count resets at local midnight and includes overnight usage. `0%` means the daily budget is exhausted. `−25%` means usage is 25% over budget. A dash (`—`) indicates missing fresh data or a zero daily budget.
- **Alternate daily and weekly** starts in daily mode and switches every 1, 2, 5, 10, 15, 30, or 60 minutes (default 5). Switching modes uses the existing reading. The mode and interval persist across launches.

The badge color reflects the window most at risk of running out, including short windows. The amount you can still spend today is floored at zero. The percentage of the daily budget remaining can be negative.

The forecast uses the average usage rate in the current window. For windows of a week or longer, elapsed and remaining time are weighted by the local calendar. Weekdays count as `1`, each weekend day counts at the configured rate, and partial days are prorated. Short windows use ordinary elapsed time. The app divides the remaining quota percentage by the average usage rate and compares the result with the time until reset in the same units.

- **Green** (teal in daily mode, grass green in weekly mode) means quota is projected to last with a margin greater than 20% of the time remaining.
- **Yellow-orange** (gold in daily mode, orange in weekly mode) means quota is projected to last with a margin of 20% or less.
- **Red** (burgundy in daily mode, red in weekly mode) means quota is projected to run out before reset or is already exhausted.
- **Gray** means the app lacks a fresh reading or the window information needed for a forecast.

The small marker at the upper edge of the percent sign is **blue** in daily mode and **ochre** in weekly mode. The background behind the number shows the forecast. When both providers are enabled, Codex appears on the left and Grok on the right. Their names appear in the menu and tooltip.

The forecast is linear and changes when usage accelerates. The app refreshes every 15 minutes, when a provider is enabled, when you choose **Refresh**, and when the Mac wakes. If no fresh reading is available after wake, it retries after 25 seconds. If a refresh fails, the app keeps the last successful reading from the current session, marks it as stale with its timestamp, and prefixes the badge value with a tilde. A detected Codex account change clears the previous account’s reading. Disabling a provider hides its summary and pauses readings. Its current window history is retained.

The daily budget is the share of remaining quota allocated to that day, adjusted for weekends. Usage since local midnight is subtracted from one budget for the whole day. The passage of time alone does not reduce it. A **red outline** indicates that the daily budget has been exceeded. The badge background still shows the forecast through the subscription reset.

The schedule allocates the budget across days until reset. Usage counts at any hour. For example, if quota resets at 02:00 on Thursday and the schedule starts at 09:00, the outgoing window allocates no budget to Thursday. If a reset falls in the middle of the scheduled day, only the time before reset counts toward the allocation. The amount you can still spend today is capped at the quota remaining in the window.

Providers report cumulative usage. If two readings straddle local midnight in the same window and are at most 20 minutes apart, the increase is assigned to the new day. After a longer gap, the first available reading becomes the baseline. Changing the schedule or resetting the quota also starts a new baseline at the next reading. The four menu metrics use the weekly window.

**Codex manual resets** shows the balance reported by `rateLimitResetCredits` after excluding credits with a known expiry in the past. Check OpenAI's rules for when a banked credit can be used. The app only displays the balance. Grok CLI does not report banked manual resets, so the menu shows a dash (`—`). [OpenAI reset rules](https://help.openai.com/en/articles/20001498-how-resets-work-in-codex)

## Data sources

- **Codex** uses local JSON-RPC calls to `account/read` and `account/rateLimits/read`. The app uses the primary Codex quota. The number of windows depends on the response. [Codex App Server](https://developers.openai.com/codex/app-server)
- **Grok** uses the official Grok Build CLI. In the tested installation of version 1.0.89, `grok usage --json` returned no quota data. The adapter runs `/usage` in the terminal interface and reads the weekly limit and reset text. Changes to that output may make the reading unavailable.

The app stores settings, the daily budget checkpoint for each window, and readings from the most recent weekly window for each subscription in local `UserDefaults`. macOS manages login item state. The signed-in CLIs query quotas through the system's network settings by default. AI Usage Bar leaves credential handling to the CLIs, discards their raw output after parsing, and makes no model requests. If a CLI is installed outside the standard directories and you use Launch at Login, make sure it is on the graphical session's `PATH`.

## Testing and development

You can set the network route for each provider independently. This example routes Codex through a local HTTP proxy and connects Grok directly.

```bash
defaults write app.aiusagebar.macos networkRoute.codex -string http://127.0.0.1:12087
defaults write app.aiusagebar.macos networkRoute.grok -string direct
```

To restore inherited network settings, run `defaults delete app.aiusagebar.macos networkRoute.codex` or `defaults delete app.aiusagebar.macos networkRoute.grok`. These settings apply only to the quota-check subprocesses.

- `make test` runs local checks for parsers, budgets, preferences, and menu structure. The AppKit smoke tests exercise language selection and subscription toggles with isolated data and no network calls.
- `/usr/bin/python3 usage.py codex` and `/usr/bin/python3 usage.py grok` query live data without the UI. They print quota windows, manual reset credits when available, and the reading time or an error code.
- `make build` creates an ad hoc signed app at `build/AI Usage Bar.app`.
- To check provider toggles, enable one provider, wait for a reading, and then enable the other. Disable the first and confirm that its summary disappears immediately while the second continues to refresh. Restart the app and confirm that only the second provider is enabled.
- Switch languages using `Settings → Language → Русский` and `Настройки → Язык → English`. Dates, forecasts, and menu items should update immediately. Compare the app's Launch at Login setting with **System Settings → General → Login Items & Extensions**.

## Porting

See the [Windows porting guide](docs/windows-port.md) for the architecture, provider integration, and acceptance checks.

### Local Codex route check (2026-12-22)

On this Mac, Codex quota reads succeed with `networkRoute.codex = direct`.
The previous explicit `http://127.0.0.1:12087` route returned `no_data`, as did
`:1188` during the same check. Only quota subprocesses use this setting;
Codex Desktop and Netbar routes are separate. Before changing it, compare
`usage.py codex` with explicit proxy variables and with those variables removed.
