-- Bundled `clipboard` extension: Alt+V puts the image on the clipboard into the prompt.
-- It saves the image as a PNG file in the data dir and inserts "[Image #1] " at the cursor, as in pi.
-- A sent prompt gets the path of each image it still names; the model sees them with the read
-- tool. A deleted mark drops its image. The bytes go from the clipboard program to the file and never
-- through Lua. Programs: wl-paste or xclip on Linux, osascript on macOS, PowerShell on Windows.
-- DEN_WL_PASTE replaces wl-paste.

local dir

den.on("session_start", function(event) dir = event.data_dir end)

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

-- Files of the pasted images, by number. The numbers go on after /new, so a prompt from the
-- history still finds its images.
local images, saved = {}, 0

den.key("alt+v", function()
  local cmd, argv = writer()
  local sep = den.platform() == "windows" and "\\" or "/"
  saved = saved + 1
  local path = table.concat({ dir, "clipboard", den.now() .. "-" .. saved .. ".png" }, sep)
  den.fs.write(path, "") -- makes the directory
  local proc = den.proc.spawn({ cmd = cmd, args = argv, env = { DEN_PASTE_FILE = path }, timeout = 10000,
    background = true })
  proc:close_stdin()
  local _, _, exit = proc:collect()
  if exit.exit ~= 0 or not den.fs.image(path) then error("the clipboard has no image", 0) end
  images[#images + 1] = path
  den.ui.insert("[Image #" .. #images .. "] ")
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
