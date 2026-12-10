# Porting AI Usage Bar to Windows

The macOS implementation is the reference for quota calculations and provider behavior. The proposed first target is a native Windows 11 x64 tray app in C# and WinForms, using a supported .NET LTS release. Verify the provider CLIs on a clean Windows machine before choosing the runtime version, packaging format, or additional architectures. This guide describes a proposed port.

## Source map

| Existing code | Windows implementation |
| --- | --- |
| [AIUsageBar.swift](../AIUsageBar.swift) | Extract provider availability, polling, and reading state from AppKit. Use a tray process with a NotifyIcon, context menu, and a small overview window for cards and charts. Keep provider requests off the UI thread. |
| [MenuUsageCard.swift](../MenuUsageCard.swift) | Recreate the four metrics, forecast, and weekly chart in the overview window. Keep textual labels accessible independently of color. |
| [Pace.swift](../Pace.swift), [Workday.swift](../Workday.swift) | Translate the forecast, calendar arithmetic, budget ledger, and weekly history to C#. Use the Swift tests as behavioral fixtures. Inject time and time zone in tests. |
| [MenuPreferences.swift](../MenuPreferences.swift) | Store settings and bounded quota history in per-user local app data. Apply proxy settings to provider subprocesses. Implement Windows sign-in startup separately from the macOS login item. |
| [usage.py](../usage.py) | Reuse the parser behavior and JSON fixtures. Replace subprocess transport, executable discovery, and the Grok terminal host for Windows. |
| [Makefile](../Makefile), [Info.plist](../Info.plist) | Add Windows build, test, and publish commands. Use Windows build metadata in About AI Usage Bar. |

Microsoft reference for the tray icon and context menu. [WinForms NotifyIcon overview](https://learn.microsoft.com/en-us/dotnet/desktop/winforms/controls/notifyicon-component-overview-windows-forms)

## Provider integration

Use the same executable resolver for availability checks and quota reads. Test discovery from a tray process as well as an interactive terminal. Handle paths with spaces and verify the actual executable or launcher formats shipped by each Windows CLI. Launch providers without shell interpolation. Keep sign-in in the official CLI and keep credentials, raw provider output, and account identifiers out of application logs.

**Codex.** First prove that the Windows CLI can start `codex app-server --listen stdio://` from a neutral temporary directory under the signed-in user. Send newline-delimited JSON-RPC over redirected pipes. Follow the macOS sequence of `initialize`, `initialized`, `account/read` with `refreshToken: false`, `account/rateLimits/read`, and another `account/read`. Match responses by ID and discard the reading if identity changes during the poll. Use asynchronous pipe reads with cancellation, a deadline, and an output limit. The current Python adapter's `select.select` on stdout is Unix-specific. Close handles and terminate only the subprocess started for the poll. [Codex App Server](https://developers.openai.com/codex/app-server)

**Grok.** First establish whether a native Windows Grok CLI exposes a structured quota command. Verify that it actually returns quota and reset information on a signed-in test machine. If the CLI requires interactive `/usage`, evaluate a Windows pseudoconsole host. The Mac adapter depends on `pty`, `fcntl`, and `termios`, and its command-picker interaction is version-sensitive. Confirm the expected picker entry before sending Enter. Cap output, enforce a deadline, and tear down only the session the app opened. Enable the provider only after this path works end to end. [Creating a Windows pseudoconsole session](https://learn.microsoft.com/en-us/windows/console/creating-a-pseudoconsole-session)

### Reading contract

The current helper emits one JSON object. Preserve these meanings even if the Windows port uses a typed in-process interface.

| Field | Meaning |
| --- | --- |
| `windows[]` | Each window has `kind`, `used` as a number from 0 to 100, optional `durationMins`, and optional `resetEpoch` in Unix seconds or provider `resetText`. The current weekly UI selects a duration of 10,080 minutes. |
| `measuredAt` | Unix seconds when the reading was collected. Interpret relative reset text against this time. |
| `resetCredits` | Optional Codex balance with `availableCount`, `deadlines` in Unix seconds, and `noExpiryCount`. Exclude known expired credits when displaying the balance. An absent balance is unknown. |
| `accountKey` | Optional local Codex history key. The Mac derives it from normalized email and the quota response account ID. A reading without a reliable key can still show current limits. Suppress account-specific history and daily remaining for that reading. |
| `errorCode` | A failed reading carries a reason such as `cli_missing`, `no_data`, `account_changed`, or `read_failed`. Preserve the distinction between an unknown value and zero. |

## Implementation order

1. **Codex proof of concept.** Verify CLI discovery, App Server account and quota responses, and process cleanup on a Windows machine. Exercise the missing CLI, signed-out CLI, and signed-in CLI cases.
2. **Codex tray release candidate.** Add the notification-area icon, overview, Settings, Refresh, About, and Quit. Show the Codex installation prompt when its CLI is missing. Both providers default to disabled. Refresh every 15 minutes and on resume, with a delayed retry for missing or stale data. Keep at most one poll per provider in flight.
3. **Quota parity.** Port daily and weekly badge modes, account-scoped history, weekend weighting, continuous chart lines, and calendar-day rollover. Add English and Russian UI, opt-out sign-in startup, and install/upgrade verification.
4. **Grok.** Add the verified Windows adapter and reuse the normalized readings. Hide Grok from Settings, the overview, and the tray when the CLI is absent. Preserve the user's enabled preference so it can take effect again after installation.

## Acceptance checks

Use [parser tests](../tests/test_usage.py), [forecast fixtures](../tests/PaceSmoke.swift), [budget fixtures](../tests/WorkdaySmoke.swift), and [menu fixtures](../tests/MenuSmoke.swift) as starting points. Test with synthetic readings before testing live accounts.

- On a fresh Windows profile, launch with neither CLI installed. The menu shows the Codex installation prompt and no Grok entry. Install Codex and confirm it becomes selectable on the next availability check. Repeat with Grok and verify that uninstalling it hides it while preserving its enabled preference.
- Confirm that a stalled or malformed provider response leaves the tray responsive and cleans up the child process. Verify refresh, resume, launch at sign-in, and clean quit under the same Windows account.
- Switch between two Codex accounts with the same weekly reset time. Check that their charts and daily baselines remain separate and that an unidentified reading exposes neither account's history.
- Compare Windows outputs with the Mac fixtures at local midnight, around a DST change, on weekends, and with a reset during scheduled hours. Keep daily budget remaining distinct from spendable weekly share. The former can be negative, and the latter is floored at zero.
- Compare chart and tray behavior for stale readings, long pauses between readings, weekly reset, and both providers enabled. Verify layout and legibility at typical Windows display scaling settings.
- Install and upgrade on a clean profile. Check that preferences and history survive the upgrade, About shows the packaged version, and launching from the installer or sign-in exposes the same provider availability as a normal tray launch.
