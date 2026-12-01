-- Only configure the mount returned by hdiutil.
on run argv
    if (count of argv) is not 1 then error "Expected one mount path"
    set mountPath to item 1 of argv
    set expectedFolder to (POSIX file mountPath) as alias
    set expectedPath to POSIX path of expectedFolder
    set backgroundAlias to (POSIX file (mountPath & "/.background/install.png")) as alias
    set backgroundHFS to backgroundAlias as text
    with timeout of 8 seconds
        tell application "Finder"
            log "Finder: opening rehearsal volume"
            open expectedFolder
            set windowID to missing value
            repeat 12 times
                set candidateIDs to id of every Finder window
                repeat with candidateID in candidateIDs
                    try
                        set candidatePath to POSIX path of (target of Finder window id (contents of candidateID) as alias)
                        if candidatePath is expectedPath then
                            set windowID to contents of candidateID
                            exit repeat
                        end if
                    on error messageText number errorNumber
                        if errorNumber is -1712 then error messageText number errorNumber
                    end try
                end repeat
                if windowID is not missing value then exit repeat
                delay 0.5
            end repeat
            if windowID is missing value then error "Finder did not open the rehearsal mount at " & expectedPath
            set targetWindow to Finder window id windowID
            if (POSIX path of (target of targetWindow as alias)) is not expectedPath then error "Unexpected Finder window target"
            log "Finder: configuring icon view"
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
            log "Finder: applying background"
            set background picture of opts to file backgroundHFS
            log "Finder: positioning icons"
            set position of item "zLoader.app" of targetFolder to {170, 208}
            set position of item "Applications" of targetFolder to {490, 208}
            delay 2
            log "Finder: closing rehearsal window"
            close targetWindow
            delay 1
        end tell
    end timeout
end run
