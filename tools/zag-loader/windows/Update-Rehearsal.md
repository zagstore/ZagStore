# Zag Loader for Windows: native update rehearsal

This kit tests automatic updates on a real Windows PC. It updates a test copy from **1.2.0 (5)** to a test-only **1.2.0 (6)**, once as an installed copy and once as a portable copy.

How it's kept apart from your real Zag Loader:

- **Separate install:** the test copies install as **Zag Loader Update Rehearsal**, in their own folder. A real Zag Loader already on the PC isn't replaced.
- **Separate trust:** they trust only this kit's test key and only the local test feed. Production Zag Loader would reject this feed.
- **Separate data** lives in `%LOCALAPPDATA%\Zag Loader Update Rehearsal`. Leave real accounts signed out of the test copies. Change appearance as a harmless persistence check. Close each copy before starting another.

The test feed expires 7 days after the kit was built. After that, Zag Loader correctly reports "Unable to check for updates." Ask for a new kit if that happens.

## Before you start

Copy the whole kit folder to the PC, for example to `Downloads`.

## A. Installed copy

1. Double-click **0 Start test feed.cmd**.
   - A window shows `Zag Loader test feed running`. Leave it open until you finish.
   - If Windows Firewall asks, choose **Cancel**. The feed only listens on this PC itself (127.0.0.1) and needs no firewall rule.
2. Run **1 Install old test version (1.2.0 build 5).exe**.
   - The installer is unsigned. Verify the supplied hashes first and keep the default installation directory.
   - Finish the installer and let it open Zag Loader.
3. Within a few seconds, the footer should show **Update available.**, and an update sheet should open on its own. The sheet should show:
   - the title "A new version of Zag Loader is available!";
   - 1.2.0 (6) and 1.2.0 (5);
   - release notes;
   - **Install Update**, then **Remind Me Later** and **Skip This Version** as plain text links.
4. Click **Install Update**.
   - A progress bar shows the download.
   - Then **Ready to Install** appears. Click **Install and Relaunch**.
5. Zag Loader closes, installs silently and opens again by itself. Check:
   - the status line says **Zag Loader was updated to 1.2.0 (6).**;
   - after the automatic check, the footer says **Up-to-date.**;
   - your language and appearance settings are unchanged.
6. Click **Check for Updates** once more. You should see "You're up to date!".

## B. Portable copy

1. Unzip **3 Portable old test version (1.2.0 build 5).zip** to a new folder, for example `Desktop\ZL Portable Test`.
2. Open `ZagLoader.exe` from that folder. Repeat steps 3 to 6 from part A.
3. Check:
   - The folder still has no `unins000.exe`, because a portable copy must never turn into an installed one.
   - No `ZL Portable Test.update-…` or `.previous-…` folders are left next to it.

## C. Damaged update (optional)

1. Unzip the portable zip again, into a different new folder.
2. Run **5 Tamper test package.cmd**.
3. Open the new portable copy and click **Install Update**. Zag Loader must refuse with "The downloaded update differs from the signed release." Your copy stays at 1.2.0 (5).
4. Run **6 Restore test package.cmd**.
5. Use **Check for Updates** again. The update should now install normally, which shows that recovery after a failed update works.

## Send back

- Run **4 Collect update log.cmd** and send the `update-log.txt` it creates. The log contains only:
  - versions and update stages, with times;
  - sanitised error messages.

  It contains no accounts, passwords or device details.
- Note which steps behaved differently from this description.

## Clean up

- Close the feed window.
- Uninstall **Zag Loader Update Rehearsal** from Settings › Apps.
- Delete the portable test folders.

Your real Zag Loader and its data are untouched by the uninstall.
