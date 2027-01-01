# Desktop Keeper

A small background tool for Mac that remembers which desktop (Space) each app window is on. After a restart or a power cut, it reopens your apps and puts their windows back on the same desktops.

- Works with any normal app, not just browsers
- Needs no special permissions, and System Integrity Protection stays on
- Sends nothing over the internet

**Mac only.** It does not work on Windows or Linux. Tested on macOS 26.6 with Apple silicon; other versions may or may not work.

## Install

Open the **Terminal** app (press Cmd + Space, type `Terminal`, press Return). Paste each command and press Return.

### Step 1: Install Apple's command line tools

```bash
xcode-select --install
```

Click **Install** in the window that appears and wait for it to finish. If it says the tools are already installed, go to step 2.

### Step 2: Download Desktop Keeper

1. On this GitHub page, click the green **Code** button, then **Download ZIP**.
2. Open your Downloads folder. If the file is still a `.zip`, double-click it.
3. You should now have a folder called `desktop-keeper-main`.

### Step 3: Install it

```bash
zsh ~/Downloads/desktop-keeper-main/install.sh
```

If macOS asks whether Terminal can access your Downloads folder, click **Allow**. When it finishes, you should see `Installed.`

### Step 4: Check that it is running

```bash
cat ~/Library/Application\ Support/Desktop\ Keeper/log.txt
```

You should see a line ending in `watching windows`.

### Step 5: Test it once

1. Put a few apps on different desktops and wait 10 seconds.
2. Save your work and restart your Mac.
3. Log in and wait 1 to 2 minutes without moving any windows.
4. Your apps should be back on their desktops.

That's all. It starts by itself at every login, and you can delete the downloaded folder.

### Installing with git instead

```bash
git clone https://github.com/faizanfareedkhan/desktop-keeper.git
cd desktop-keeper
./install.sh
```

## Everyday use

There is nothing to do. It saves your layout whenever you open, close or move a window, and each Mac remembers its own layout.

To see what it sees, list your open windows and their desktops:

```bash
~/Library/Application\ Support/Desktop\ Keeper/desktop-keeper list
```

To move a window yourself, use a window number from that list and a desktop number. This example moves window 123 to desktop 2:

```bash
~/Library/Application\ Support/Desktop\ Keeper/desktop-keeper move 123 2
```

## Update

Download the ZIP again, replace the old folder, and repeat step 3.

## Uninstall

```bash
launchctl bootout gui/$(id -u)/com.desktopkeeper.agent
rm ~/Library/LaunchAgents/com.desktopkeeper.agent.plist
```

Or run `uninstall.sh` from the downloaded folder. To also delete the program, the saved layout and the log:

```bash
rm -r ~/Library/Application\ Support/Desktop\ Keeper
```

## Problems

**"Install Apple's command line tools first"**
Do step 1, wait for it to finish, then repeat step 3.

**"no such file or directory" in step 3**
The folder is somewhere else or has another name. Type `zsh ` (with a space after it), drag `install.sh` from Finder into the Terminal window, and press Return.

**An app came back on the wrong desktop**
- Check whether the app is pinned: right-click its Dock icon, then **Options**. Choose **None** under Assign To.
- Look at the log with the command in step 4. It shows where each window was sent.

**Is it running?**
This should show `job state = running`:

```bash
launchctl print gui/$(id -u)/com.desktopkeeper.agent | grep "job state"
```

## Limits

- It moves windows with private macOS functions, so a macOS update could break it.
- It can't read window titles, so same-sized windows of one app on different desktops may be swapped.
- Full-screen windows aren't saved.
- It restores apps and their desktops. Tabs, files and chats inside an app depend on that app.
- If you quit one app and reopen it without a restart, it isn't moved.
- After a power cut you still have to turn the Mac on and log in.

## How it works

1. Every 5 seconds it checks which windows are open and which desktop each one is on, and saves any change to disk.
2. At login it compares the current login session with the saved one. If they differ, it restores the layout.
3. It opens saved apps that aren't running, waits for their windows, and moves each one to its saved desktop.

After a power cut, Chromium browsers wait for a click on "Restore". For Brave, Chrome, Edge and Vivaldi, the tool clears that crash mark while the browser is closed, then opens each profile that was in use. Only Brave and Chrome have been tested.

The code is in [`desktop-keeper.m`](desktop-keeper.m).
