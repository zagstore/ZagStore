-- Scope every change to the actual mounted rehearsal image, not a disk name.
on run argv
    if (count of argv) is not 1 then error "Expected one mount path"
    set mountPath to item 1 of argv
    set expectedFolder to (POSIX file mountPath) as alias
    set expectedPath to POSIX path of expectedFolder
    set backgroundAlias to (POSIX file (mountPath & "/.background/install.png")) as alias
    tell application "Finder"
        activate
        open expectedFolder
        set targetWindow to missing value
        -- Disk Arbitration and Finder registration are asynchronous.
        repeat 40 times
            repeat with candidateWindow in Finder windows
                try
                    set candidatePath to POSIX path of (target of candidateWindow as alias)
                    if candidatePath is expectedPath then
                        set targetWindow to contents of candidateWindow
                        exit repeat
                    end if
                end try
            end repeat
            if targetWindow is not missing value then exit repeat
            delay 0.5
        end repeat
        if targetWindow is missing value then error "Finder did not open the rehearsal mount at " & expectedPath
        if (POSIX path of (target of targetWindow as alias)) is not expectedPath then error "Unexpected Finder window target"
        set targetFolder to target of targetWindow
        set current view of targetWindow to icon view
        set toolbar visible of targetWindow to false
        set statusbar visible of targetWindow to false
        set bounds of targetWindow to {160, 160, 820, 565}
        set opts to icon view options of targetWindow
        set arrangement of opts to not arranged
        set icon size of opts to 104
        set text size of opts to 13
        set label position of opts to bottom
        set background picture of opts to file (backgroundAlias as text)
        set position of item "zLoader.app" of targetFolder to {170, 208}
        set position of item "Applications" of targetFolder to {490, 208}
        delay 2
        close targetWindow
        delay 1
    end tell
end run
