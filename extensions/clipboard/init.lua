-- Bundled `clipboard` extension: Alt+V puts the image on the clipboard into the prompt or the answer of a form.
-- It saves the image as a PNG file in the temp directory and inserts "[Image #1] " at the cursor, as in pi.
-- A sent prompt gets the path of each image it still names; the model sees them with the read
-- tool. The answer of a form gets its images from den. A deleted mark drops its image. The bytes go
-- from the clipboard program to the file and never through Lua. Programs: wl-paste or xclip on Linux, osascript on macOS, PowerShell on Windows.
-- DEN_WL_PASTE replaces wl-paste.

local paths = require("den.paths")

-- The command that writes the clipboard image to the file in $DEN_PASTE_FILE. It fails, or
-- leaves the file empty, when the clipboard has no image.
local function writer()
  local platform = den.platform()
  if platform == "macos" then
    return "/usr/bin/osascript", { "-e", 'set png to the clipboard as «class PNGf»', "-e",
      'set out to open for access POSIX file (system attribute "DEN_PASTE_FILE") with write permission',
      "-e", "write png to out", "-e", "close access out" }
  end
  if platform == "windows" then
    return den.proc.which("powershell") or "powershell", { "-NoProfile", "-NonInteractive", "-STA", "-Command",
      "Add-Type -AssemblyName System.Windows.Forms, System.Drawing; "
        .. "$i = [Windows.Forms.Clipboard]::GetImage(); if (-not $i) { exit 1 }; "
        .. "$i.Save($env:DEN_PASTE_FILE, [Drawing.Imaging.ImageFormat]::Png)" }
  end
  local wayland = den.env("WAYLAND_DISPLAY")
  local wl_paste = den.proc.which(den.env("DEN_WL_PASTE") or "wl-paste")
  if wayland and wayland ~= "" and wl_paste then
    return "/bin/sh", { "-c", 'exec "$0" --no-newline --type image/png > "$DEN_PASTE_FILE"', wl_paste }
  end
  if den.proc.which("xclip") then
    return "/bin/sh", { "-c", 'exec xclip -selection clipboard -target image/png -out > "$DEN_PASTE_FILE"' }
  end
  error("install wl-clipboard (Wayland) or xclip (X11) to paste images", 0)
end

-- A path for a new image that only the user can read. It is not from den.fs.temp, whose files go at
-- /reload: the model can read an image later. Nothing but the system removes it.
local function new_file()
  if den.platform() == "windows" then
    -- This temp directory belongs to the user.
    local temp = den.env("TMP") or den.env("TEMP") or error("TEMP is not set", 0)
    return paths.join(temp, "den-clipboard-" .. den.now() .. ".png")
  end
  -- Other users share this one, so the image gets a directory that mktemp makes for the user alone.
  local template = paths.join(den.env("TMPDIR") or "/tmp", "den-clipboard-XXXXXX")
  local out, err, exit = den.proc.spawn({ cmd = "mktemp", args = { "-d", template }, timeout = 10000,
    background = true }):collect()
  if exit.exit ~= 0 then error("cannot make a temp directory: " .. err, 0) end
  return paths.join((out:gsub("\n$", "")), "image.png")
end

-- Files of the pasted images, by number. The numbers go on after /new, so a prompt from the
-- history still finds its images. A record takes them over a /reload.
local images = {}

den.on("shutdown", function(event)
  if event.reason == "reload" and #images > 0 then den.record({ images = images }) end
end)

den.on("session_start", function(event)
  local last = event.records[#event.records]
  if last and #images == 0 then images = last.images end
end)

den.key("alt+v", function()
  local cmd, argv = writer()
  local path = new_file()
  local proc = den.proc.spawn({ cmd = cmd, args = argv, env = { DEN_PASTE_FILE = path }, timeout = 10000,
    background = true })
  proc:close_stdin()
  local _, _, exit = proc:collect()
  if exit.exit ~= 0 or not den.fs.image(path) then error("the clipboard has no image", 0) end
  images[#images + 1] = path
  den.ui.insert("[Image #" .. #images .. "] ", { image = path })
end, { action = "app.clipboard.pasteImage", description = "Put the image on the clipboard into the prompt" })

den.on("prompt", function(event)
  local lines, seen = {}, {}
  for n in event.text:gmatch("%[Image #(%d+)%]") do
    n = tonumber(n)
    if images[n] and not seen[n] then
      seen[n] = true
      lines[#lines + 1] = "Image #" .. n .. ": " .. images[n]
    end
  end
  if #lines == 0 then return nil end
  return event.text .. "\n\nThe user pasted these images. See them with the read tool, all in one step:\n"
    .. table.concat(lines, "\n")
end)
