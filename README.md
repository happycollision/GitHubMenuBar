> A note from "the author". This note you are reading is the only code I manually contributed to this repo. I've never looked at a single file, only diffs presented to me from Claude Code. So you need to ask yourself if you trust me and also if you trust Claude Code before you download, install, and run this thing. Mostly if you trust Claude Code, honestly. I am really just the the VP of Product for this thing: technically knowledgeable, but not necessarily about this language or this codebase in particular. (I've literally never hand-coded a lick of Swift in my life so far.)
> 
> But this toolbar app sure does scratch an itch that I personally have.

# Lockkeeper

A lightweight macOS menu bar application that monitors GitHub pull requests where you've been requested as a reviewer. A lockkeeper keeps boats moving through the canal, and this app keeps your reviews moving so no one's ship has to drop anchor waiting for you.

Lockkeeper used to be called GitHub Menu Bar. Installing Lockkeeper with the install script replaces `GitHubMenuBar.app`, and your settings and profiles carry over. Launch at Login does not, so turn it on again in Lockkeeper's settings.

## Features

- **Menu Bar Integration**: Displays as an icon in your macOS menu bar with a badge count of pending reviews
- **Automatic Updates**: Refreshes every 5 minutes by default (configurable), and when you open the menu if the list is more than a minute old
- **Light on Power**: One request to GitHub per refresh, none while the display is asleep or the screen is locked, and fewer in Low Power Mode
- **Quick Access**: Click any PR to open it directly in your default browser
- **Manual Refresh**: Force refresh at any time from the menu
- **Status Filtering**: Filter PRs by status (Open, Draft, Merged, Closed) - defaults to showing only Open and Draft PRs
- **GitHub CLI Integration**: Uses the `gh` CLI for authentication, so no additional setup needed if you're already authenticated. The app reads your token from `gh` and keeps it in memory only

## Installation

### Quick Install (Recommended)

**YOLO mode (full auto install):**

```bash
curl -fsSL https://raw.githubusercontent.com/happycollision/GitHubMenuBar/main/install.sh | bash -s -- --yolo
```

This will:
- Download and extract the latest release
- Remove quarantine attributes (allows unsigned app to launch normally)
- Move to `/Applications` folder (requires admin privileges)
- Check for GitHub CLI and prompt if not installed

Equivalent to using `--remove-quarantine --move-to-applications` flags.

**Note:** Moving to `/Applications` works automatically for admin users on macOS. If you're not an admin user, use the conservative installation method instead.

**Conservative installation (you handle the final steps):**

```bash
curl -fsSL https://raw.githubusercontent.com/happycollision/GitHubMenuBar/main/install.sh | bash
```

This will download and extract only. You'll need to:
1. Manually copy the app to `/Applications`
2. Right-click and select "Open" on first launch (unsigned app)
   - **Note**: If you have strict Gatekeeper settings, right-click may not work. You'll need to manually run: `xattr -cr /Applications/Lockkeeper.app`

**Security note:** The installer is [open source and versioned in this repo](install.sh) - review it before running. The `--remove-quarantine` flag runs `xattr -cr` to tell macOS to trust this specific app (doesn't affect system-wide security). The `--move-to-applications` flag moves the app to `/Applications`.

**More Options:**

```bash
# List all available versions (no installation)
curl -fsSL https://raw.githubusercontent.com/happycollision/GitHubMenuBar/main/install.sh | bash -s -- --list-versions

# Install specific version (YOLO mode)
curl -fsSL https://raw.githubusercontent.com/happycollision/GitHubMenuBar/main/install.sh | bash -s -- --version v0.3.0 --yolo

# Full installation with explicit flags (same as --yolo)
curl -fsSL https://raw.githubusercontent.com/happycollision/GitHubMenuBar/main/install.sh | bash -s -- --remove-quarantine --move-to-applications

# Show all options
curl -fsSL https://raw.githubusercontent.com/happycollision/GitHubMenuBar/main/install.sh | bash -s -- --help
```

### Manual Installation

1. **Download the latest release**:
   - Go to the [Releases page](https://github.com/happycollision/GitHubMenuBar/releases)
   - Download `Lockkeeper.zip`

2. **Extract and install**:
   - Extract the ZIP file
   - Move `Lockkeeper.app` to your `/Applications` folder

3. **First launch** (unsigned app):
   - Right-click the app and select **Open**
   - Click **Open** in the security dialog
   - **Note**: If you have strict Gatekeeper settings, right-click may not work. Run: `xattr -cr /Applications/Lockkeeper.app`

4. **Install and authenticate GitHub CLI**:
   ```bash
   brew install gh
   gh auth login
   ```

## Prerequisites

To run this app, you need:

1. **macOS 13.0 (Ventura) or later**
2. **GitHub CLI (`gh`) 2.17.0 or later**: Install and authenticate

### Installing and Authenticating GitHub CLI

```bash
# Install gh (if not already installed)
brew install gh

# Authenticate with GitHub
gh auth login
```

Follow the prompts to authenticate with your GitHub account.

## Building from Source

If you prefer to build from source instead of using a pre-built release:

### Prerequisites for Building

1. **macOS 13.0 (Ventura) or later**
2. **Xcode** (for building the app)
3. **Swift 6.2+**

### Option 1: Command Line Build

```bash
# Clone or navigate to the project directory
cd GitHubMenuBar

# Build the project
swift build -c release

# The executable will be at:
# .build/release/Lockkeeper
```

### Option 2: Build with Xcode (Recommended for Menu Bar App)

1. Open the project in Xcode:
   ```bash
   open Package.swift
   ```

2. In Xcode, select the `Lockkeeper` scheme

3. Build and run the project (⌘R)

   **Note**: When running from Xcode, you'll see the menu bar icon appear in your system menu bar

### Creating a Standalone App Bundle

To create a proper `.app` bundle that you can copy to your Applications folder:

1. Open the project in Xcode: `open Package.swift`

2. Go to **Product** → **Archive**

3. Once the archive is complete, click **Distribute App** → **Copy App**

4. Save the app bundle to a location of your choice

5. Copy `Lockkeeper.app` to your `/Applications` folder

6. **Important**: To make the app a menu bar-only app (no dock icon), you need to modify the Info.plist:
   - Right-click on `Lockkeeper.app` and select **Show Package Contents**
   - Navigate to `Contents/`
   - Open `Info.plist` in a text editor
   - Add the following key:
     ```xml
     <key>LSUIElement</key>
     <true/>
     ```
   - Save the file

   Alternatively, use the `Info.plist` file included in the repository as a reference.

## Running the App

1. Launch the app (double-click or run from Xcode)

2. Look for the list icon in your menu bar (top-right area)

3. Click the icon to see your pending PR reviews

4. Click any PR to open it in your browser

5. Use the "Refresh" option to manually update the list

6. Use "Filter by Status" to customize which PR statuses are shown (see below)

7. Use "Quit" to close the app

## Filtering by Status

The app allows you to filter which PRs are displayed based on their status:

1. Click the menu bar icon to open the menu

2. Navigate to **Filter by Status** at the bottom of the menu

3. Check or uncheck the status types you want to see:
   - **Open**: Non-draft open PRs
   - **Draft**: Draft PRs (subset of open PRs)
   - **Merged**: PRs that have been merged
   - **Closed**: PRs that were closed without merging

4. Changes are saved automatically and persist across app restarts

5. The PR list will refresh immediately to show only the selected statuses

**Default behavior**: By default, the app shows only **Open** and **Draft** PRs (excludes Merged and Closed). This keeps the menu focused on actionable review requests.

## How It Works

The app works by:

1. Asking the `gh` CLI for your token once (`gh auth token`) and keeping it in memory. The app never writes the token to disk, and asks `gh` again only if GitHub rejects the token or your `gh` login changes
2. Sending one request to GitHub's GraphQL API that searches for PRs with `review-requested:@me`
3. Parsing the response to display in the menu
4. Refreshing on your configured interval (5 minutes by default), skipping refreshes while the display is asleep or the screen is locked
5. Opening PR URLs in your default browser when clicked

## Troubleshooting

### "GitHub CLI (gh) is not installed"

Install the GitHub CLI:
```bash
brew install gh
```

### "Not authenticated with GitHub"

Authenticate with GitHub:
```bash
gh auth login
```

### "Could not reach GitHub"

Your Mac is offline or GitHub is unreachable. The menu keeps showing the last list it fetched. The app tries again 30 seconds later and at every scheduled refresh.

### The app doesn't appear in the menu bar

- Make sure you've built and run the app
- Check if `LSUIElement` is set to `true` in the Info.plist
- Try restarting the app

### No PRs showing up

- Verify you have pending review requests: `gh pr list --search "review-requested:@me"`
- Check your GitHub notifications to confirm you have review requests
- Try the "Refresh" option in the menu

## Sharing with Others

Simply direct them to this repository! They can:

1. **Use the installer** (easiest):
   ```bash
   curl -fsSL https://raw.githubusercontent.com/happycollision/GitHubMenuBar/main/install.sh | bash -s -- --yolo
   ```
2. **Use pre-built releases**: Download from the [Releases page](https://github.com/happycollision/GitHubMenuBar/releases)
3. **Build from source**: Clone the repository and follow the build instructions above

All users will need to have the GitHub CLI installed and authenticated.

## Development

The project structure:

```
GitHubMenuBar/
├── Package.swift              # Swift Package Manager configuration
├── Sources/
│   └── Lockkeeper/
│       ├── Lockkeeper.swift          # Main app entry point
│       ├── Models.swift              # Data models for PRs
│       ├── GitHubCLI.swift           # Reads the token from the gh CLI
│       ├── GitHubService.swift       # Fetches review requests from GitHub
│       └── MenuBarController.swift   # Menu bar UI logic
├── Tests/
│   └── LockkeeperTests/
│       ├── ModelsTests.swift         # Unit tests for models
│       ├── AppSettingsTests.swift    # Unit tests for settings
│       ├── GitHubServiceTests.swift  # Tests for fetching review requests
│       └── IntegrationTests.swift    # Integration tests
├── icons/
│   ├── Lockkeeper.icon/       # Source Liquid Glass icon (requires Xcode)
│   └── AppIcon.png            # Exported PNG for CI builds
├── scripts/
│   └── build_release.sh       # Build and package script
├── Info.plist                 # macOS app configuration
└── TESTING.md                 # Testing guide and documentation
```

### App Icon Workflow

The app uses Apple's new Liquid Glass icon format (`.icon`), but since this project is built with Swift Package Manager (not Xcode), we can't use the `.icon` format directly in CI/CD pipelines.

**Current Workflow:**
1. **Source**: `icons/Lockkeeper.icon/` - The original Liquid Glass icon created with [Icon Composer](https://developer.apple.com/icon-composer/)
2. **Build-ready**: `icons/AppIcon.png` - A 1024x1024 PNG export of the icon
3. **CI/CD**: The build script (`scripts/build_release.sh`) automatically generates an `.icns` file from the PNG using native macOS tools (`sips` and `iconutil`)

**To update the app icon:**
1. Edit the icon in Icon Composer (opens `icons/Lockkeeper.icon/`)
2. Export a new 1024x1024 PNG as `icons/AppIcon.png`
3. Commit both files to the repository
4. The build script will automatically generate the `.icns` file

**Future Improvement:**
Once Apple provides CLI tools to compile `.icon` bundles directly (or when the project moves to Xcode), we can use the Liquid Glass icon format with all its dynamic effects. Until then, the PNG-based workflow ensures CI/CD compatibility while maintaining the source `.icon` file for future use.

### Testing

The project includes comprehensive unit and integration tests:

```bash
# Run all tests (57 tests)
swift test

# Run specific test suite
swift test --filter ModelsTests
swift test --filter AppSettingsTests
swift test --filter IntegrationTests
```

**Test Coverage:**
- ✅ 57 automated tests covering business logic
- ✅ PR filtering, sorting, and grouping
- ✅ Settings management and persistence
- ✅ Model serialization and data transformations
- ✅ Fast execution (< 0.1 seconds)

For detailed testing documentation, see [TESTING.md](TESTING.md).

## License

This project is provided as-is for use within your organization.

## Requirements

- macOS 13.0+
- Swift 6.2+
- GitHub CLI (`gh`)
