# Installs the latest den release on Windows, or updates an installed one.
#
#   irm https://raw.githubusercontent.com/saifymatteo/den/main/install.ps1 | iex
#
# While the repository is private, the download goes through `gh` (run `gh auth login` first).
#
# DEN_VERSION      a release tag, for example v0.1.0 (default: the latest release)
# DEN_ARCHIVE      a local archive with its .sha256 file beside it; nothing is downloaded
# DEN_INSTALL_DIR  the files of den (default %LOCALAPPDATA%\den); its bin directory goes on the user PATH

# In a function, so its settings do not leak into the shell that runs `iex`.
function Install-Den {
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue' # Windows PowerShell downloads very slowly with the bar.
  $repo = 'saifymatteo/den'
  $name = 'den-windows-x64.zip'
  $dir = if ($env:DEN_INSTALL_DIR) { $env:DEN_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'den' }
  $tmp = Join-Path ([IO.Path]::GetTempPath()) "den-install-$([Guid]::NewGuid())"
  New-Item -ItemType Directory $tmp | Out-Null
  try {
    $archive = $env:DEN_ARCHIVE
    if (-not $archive) {
      Get-DenArchive $repo $name $tmp
      $archive = Join-Path $tmp $name
    }

    $want = ((Get-Content "$archive.sha256" -TotalCount 1) -split ' ')[0]
    $have = (Get-FileHash $archive -Algorithm SHA256).Hash
    if ($want -ne $have) { throw "den install: SHA-256 mismatch for ${archive}: expected $want, got $have" }

    Expand-Archive $archive (Join-Path $tmp 'files')
    $files = Join-Path $tmp 'files\den'
    & (Join-Path $files 'bin\den.exe') --help | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'den install: this den does not run on this system; nothing was installed' }

    Copy-DenFiles $files $dir
  } finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
  }

  $bin = Join-Path $dir 'bin'
  Add-UserPath $bin
  Write-Host "installed $bin\den.exe; restart a running den to use it"
}

# Puts the archive and its .sha256 file in $to.
function Get-DenArchive($repo, $name, $to) {
  $version = $env:DEN_VERSION
  $path = if ($version) { "download/$version" } else { 'latest/download' }
  $url = "https://github.com/$repo/releases/$path/$name"
  try {
    Invoke-WebRequest "$url.sha256" -OutFile (Join-Path $to "$name.sha256") -UseBasicParsing
  } catch {
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
      throw "den install: cannot download $url. If the repository is private, install gh and run: gh auth login"
    }
    $tag = @(if ($version) { $version })
    gh release download @tag --repo $repo --dir $to --pattern $name --pattern "$name.sha256"
    if ($LASTEXITCODE -ne 0) { throw "den install: gh cannot download $name from $repo" }
    return
  }
  Invoke-WebRequest $url -OutFile (Join-Path $to $name) -UseBasicParsing
}

# Windows locks the files of a running den against writing, but lets them take
# another name. The old files go away on the next install.
function Copy-DenFiles($from, $to) {
  if (Test-Path $to) {
    Get-ChildItem $to -Recurse -Filter '*.den-old' | Remove-Item -Force -ErrorAction SilentlyContinue
  }
  foreach ($file in Get-ChildItem $from -Recurse -File) {
    $target = Join-Path $to $file.FullName.Substring($from.Length + 1)
    New-Item -ItemType Directory (Split-Path $target) -Force | Out-Null
    if (Test-Path $target) { Move-Item $target "$target.$([Guid]::NewGuid()).den-old" }
    Copy-Item $file.FullName $target
  }
}

function Add-UserPath($bin) {
  if (($env:Path -split ';') -notcontains $bin) { $env:Path = "$bin;$env:Path" }
  # Read without expansion: writing the expanded value back would freeze entries such as %USERPROFILE%\bin.
  $key = Get-Item 'HKCU:\Environment'
  $path = $key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
  if (($path -split ';') -contains $bin) { return }
  Set-ItemProperty 'HKCU:\Environment' Path (@($bin, $path) -ne '' -join ';') -Type ExpandString
  # Any change through this call tells running programs to read the environment again.
  [Environment]::SetEnvironmentVariable('DEN_INSTALL_REFRESH', $null, 'User')
  Write-Host "added $bin to your PATH; open a new terminal to use it"
}

Install-Den
