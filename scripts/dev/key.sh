#!/bin/zsh
# usage: key.sh <pid> text "<string>" | key.sh <pid> code <keycode> [cmd|shift|option|ctrl]
# Types only if that process is frontmost (checked in the same script), so keys never land in another app.
osascript - "$@" <<'AS'
on run argv
  set thePid to (item 1 of argv) as integer
  tell application "System Events"
    -- By its pid here, not through a variable: AppleScript keeps a process by its name, and with two copies of the app
    -- running it then asked about the other one.
    if (unix id of first process whose frontmost is true) is not thePid then return "NOT FRONTMOST, skipped"
    if item 2 of argv is "text" then
      keystroke (item 3 of argv)
    else
      set k to (item 3 of argv) as integer
      if (count of argv) > 3 then
        set m to item 4 of argv
        if m is "cmd" then
          key code k using command down
        else if m is "shift" then
          key code k using shift down
        else if m is "ctrl" then
          key code k using control down
        else
          key code k using option down
        end if
      else
        key code k
      end if
    end if
  end tell
  return "ok"
end run
AS
