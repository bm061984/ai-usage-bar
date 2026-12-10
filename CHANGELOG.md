# Changelog

## Unreleased

- Add separate one-week quota plans for Codex and Grok with a manual reset target after 3.5 days.

- Extend the default quota planning hours to 09:00–22:00 local time.

- Keep separate weekly graphs and daily budget checkpoints for Codex accounts.

- Show weekly planned and observed quota usage for Codex and Grok directly in the menu.

- Refresh quota readings on macOS wake, with one delayed retry if a provider still has no current reading.
- Remove the Workday settings submenu without changing existing quota allocations.

- Tray badges can show signed daily budget remaining, weekly quota used, or alternate between them on a configurable interval. The overview, quota forecasts and budget warnings remain independent of the badge display mode.
- Daily and weekly badges use distinct palettes, with green shades for normal forecasts in both modes.
- Show an unstarted daily allowance as 100% before work when fresh quota data confirms a positive plan.
- Reduce the menu to weekly quota left and reset time, today's spendable weekly share, daily budget left, and banked resets.
- Label today's plan as weekday or weekend, and show the configured weekend rate on the same line as today's spendable amount.
- Remove intraday blocks and their blue-dot warning; track one allowance for the whole day.
- Track daily spend from local midnight, including usage before the scheduled workday.
- Make daily and weekly badges easier to tell apart with distinct greens and fixed blue and ochre mode markers. Remove provider names from the badges to make room for larger percentages.
- Place mode letters over the upper-right edge of the percent sign to narrow the badges.

## 0.3.0

- Compact tray overview with separate provider details and settings submenus.
- Show provider-reported weekly quota left separately from the daily plan; allocate the daily plan only over scheduled work hours before reset.
- Label the daily budget and the usage since the first reading on separate lines, with the quota window named explicitly.

## 0.2.0

- English and Russian menus, dates, and status messages; language changes take effect immediately.
- Native macOS login item, enabled on first launch of the installed app and configurable in its menu.
- Higher-contrast usage cards with bold percentages and colored consumption bars.
- Weekend-weighted forecast and a recommended allowance for the rest of the day. Saturday and Sunday default to 30% of a weekday each.
- Codex banked manual resets and nearest known expiry, shown separately from scheduled quota resets.
- Configurable workday split into four blocks. A blue dot marks a block over budget; a red outline marks the day over budget. The badge background still shows the subscription forecast.

## 0.1.0

- Independent Codex and Grok subscriptions using the locally signed-in CLIs.
- Usage percentage on each macOS menu bar badge; color forecasts whether quota will last until reset at the current average pace.
- Per-window reset, time remaining, and last measurement in the menu; stale or unavailable data stays neutral.
