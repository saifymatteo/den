-- Bundled `clipboard` extension: /paste [request] sends the image on the clipboard.
-- It saves the image as a PNG file in the data dir and sends a prompt with its path; the model
-- sees the image with the read tool. The bytes go from the clipboard program to the file and never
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

den.command("paste", function(args)
  local cmd, argv = writer()
  local sep = den.platform() == "windows" and "\\" or "/"
  local path = table.concat({ dir, "clipboard", den.now() .. ".png" }, sep)
  den.fs.write(path, "") -- makes the directory
  local proc = den.proc.spawn({ cmd = cmd, args = argv, env = { DEN_PASTE_FILE = path }, timeout = 10000 })
  proc:close_stdin()
  local _, _, exit = proc:collect()
  if exit.exit ~= 0 or not den.fs.image(path) then error("the clipboard has no image", 0) end
  local request = args ~= "" and args or "Look at this image."
  den.prompt(request .. "\n\nThe image is in " .. path .. ". See it with the read tool.",
    { label = request .. " [pasted image]" })
end, { description = "[request] — Send the image on the clipboard" })
