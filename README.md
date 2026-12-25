# AW Widgets

Native macOS **WidgetKit** extension that shows **screen time per ActivityWatch category**.

## Where did your week go?

![Two large widgets compare All Categories and Work. Below them, a medium widget shows daily totals and two small widgets track Work and Reading.](docs/images/category-focus.png)

*Light mode with sample data. With AFK filtering off and continuous recording, Monday through Saturday each show 24 hours. Sunday is still in progress.*

Follow the blue segments in **All**. They add up to **26h 59m** of Work. Click **Focus** to see where those hours went. Development alone took **12h 30m**, and Wednesday had the most meetings.

The **large** widget pairs each color with a category, percentage, and total. The **medium** keeps the chart and controls in half the space. Use **small** widgets to follow individual categories side by side.

### Set up your view

Right-click the widget and choose **Edit Widget**. Pick a category and a time range. AW Widgets uses your existing ActivityWatch rules and colors.

<img src="docs/images/widget-settings.png" width="396" alt="Example settings with Work, Week, Exclude AFK Time off, and Automatic widget slot">

*Illustration of the widget settings. The macOS panel may look different.*

On medium and large widgets, click **All** or **Focus** to switch views. Click **T** for today’s hourly chart or **W** to return to the week.

## Requirements

- macOS 14+
- [ActivityWatch](https://activitywatch.net) running locally (`http://127.0.0.1:5600`)
- Xcode 16+ (and [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`)

## Quick start

```bash
# Generate the Xcode project (after editing project.yml)
xcodegen generate

# Build
xcodebuild -scheme AWWidgets -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath ./DerivedData \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO build

# Install and run so macOS discovers the widget extension
make run
```

Or open `AWWidgets.xcodeproj` in Xcode and Run (`⌘R`).

## Install a release

1. Download `AWWidgets-macos-universal.zip` from the latest [GitHub release](../../releases/latest).
2. Unzip it and move `AWWidgets.app` to `/Applications`.
3. Open the app once, then add **AW Categories** from Notification Center's **Edit Widgets** screen.
4. The release is not notarized. On first launch, Control-click `AWWidgets.app`, choose **Open**, then confirm **Open**.

Create a release by pushing a version tag such as `v0.1.0`; GitHub Actions builds and attaches the universal macOS archive.

### Add the widget

1. Run `make run` to install **AWWidgets** in `/Applications` and register the extension. It runs in the background with no menu bar or Dock icon.
2. Right-click the desktop / Notification Center → **Edit Widgets**.
3. Search for **AW Categories**.
4. Add Small / Medium / Large.
5. Right-click the widget and choose **Edit Widget**.

### Focus on one category

Choose **Work** in **Focus Category**, **Week** in **Time Range**, and turn off **Exclude AFK Time** to count all recorded Work window time on this Mac, including time away.

- **Focus Category** lists top-level categories from ActivityWatch. In focus mode, bars and the list group activity by immediate child. Deeper paths roll up into that child. Time assigned directly to the selected root keeps its own segment. Choose **All Categories** to stack each bar by top-level category. The large widget lists the five most active categories, using the same colors as the bars.
- **Time Range** controls the headline and breakdown. Choose Today, Yesterday, Week or 7-days. Day and week boundaries follow ActivityWatch settings.
- **Exclude AFK Time** is on by default. Turning it off skips the AFK watcher entirely.

For **Week**, the chart starts on your configured first weekday and leaves future days blank. **7-days** shows the six preceding days and today. Medium and large widgets label daily bars in hours and minutes.

**Today** and **Yesterday** show 24 hourly slots starting at your ActivityWatch day boundary. The bars and list use the same category and AFK settings. Small and medium widgets use the space for the chart.

On medium and large widgets, switch between **All** and **Focus** and select **T** (Today), **Y** (Yesterday), **W** (Week) or **7D** (7-days). Focus returns to the last selected root, falling back to Work or the first available root. All pins the last focused category to the base of each bar without reordering the list. Small widgets use Edit Widget for both choices.

**Widget Slot** separates saved selections. Automatic uses the widget size, configured category, time range and AFK setting. For identical copies or to keep a stable slot across configuration changes, assign distinct slots in Edit Widget. With a numbered slot, changing the category or range in Edit Widget resets the corresponding selection. Automatic can restore earlier selections when you return to a previous configuration.

## Architecture

Categories and rules come from your AW settings (`GET /api/0/settings` → `classes`). Time is queried from local window events, optionally AFK-filtered, then categorized with the same Query2 `categorize()` path the web UI uses.

```
ActivityWatch (localhost:5600)
        │
        ▼
  WidgetKit extension (queries AW and caches snapshots)
        │
        ▼
  ~/Library/Application Support/aw-widgets/
```

Shared code lives in `Shared/`:

- `AWClient.swift` — REST + Query2 category summary
- `Models.swift` — time ranges, snapshot models, colors
- `SharedStore.swift` — shared settings cache and daily report cache per AFK mode

## Configuration

The widget connects to ActivityWatch at `127.0.0.1:5600`. Categories are edited in ActivityWatch → **Settings → Categorization**.

The widget caches category rules, colors and day/week boundaries locally on first use. After changing these in ActivityWatch, click **↻** beside the update time on any widget to refresh settings across all widgets. Activity totals still update automatically. macOS controls when updates appear.

If ActivityWatch hasn’t saved any category rules yet, the widget checks again on the next update. If ActivityWatch goes offline, **Offline · Cached** shows the last report for the same settings, AFK mode and ActivityWatch day. Start ActivityWatch to fetch a new report after your configured day starts, after refreshing settings, or when upgrading from a version that stored separate snapshots for each time range.

## Development notes

Run `make test` to check category totals, AFK query selection and day boundaries without a running server.

- The widget is sandboxed and has network-client access to reach `localhost`.
- Snapshots are stored in the widget extension's Application Support container.

## License

[MIT](LICENSE)
