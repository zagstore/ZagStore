-- Only operate on the newly mounted rehearsal image, never an existing disk.
on run argv
    set mountPath to item 1 of argv
    set expectedFolder to (POSIX file mountPath) as alias
    tell application "Finder"
        set targetDisk to disk "zLoader"
        if (targetDisk as alias) is not expectedFolder then error "Unexpected zLoader volume"
        open targetDisk
        set targetWindow to container window of targetDisk
        set current view of targetWindow to icon view
        set toolbar visible of targetWindow to false
        set statusbar visible of targetWindow to false
        set bounds of targetWindow to {160, 160, 820, 565}
        set opts to icon view options of targetWindow
        set arrangement of opts to not arranged
        set icon size of opts to 104
        set text size of opts to 13
        set label position of opts to bottom
        set background picture of opts to file ".background:install.png" of targetDisk
        set position of item "zLoader.app" of targetDisk to {170, 208}
        set position of item "Applications" of targetDisk to {490, 208}
        update targetDisk without registering applications
        delay 2
        close targetWindow
    end tell
end run
