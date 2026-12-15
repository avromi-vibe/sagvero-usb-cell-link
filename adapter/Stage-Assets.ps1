param([string]$TunArchiveSha256)
$ErrorActionPreference = 'Stop'
$destination = Join-Path $PSScriptRoot 'bin'
$staging = Join-Path $PSScriptRoot ('staging-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $staging -Force | Out-Null
# Download/stage only. This script never creates an adapter or installs a driver.
$wintunZip = Join-Path $staging 'wintun.zip'
Invoke-WebRequest -Uri 'https://www.wintun.net/builds/wintun-0.14.1.zip' -OutFile $wintunZip -UseBasicParsing
if ((Get-FileHash -LiteralPath $wintunZip -Algorithm SHA256).Hash -ne '07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51') { throw 'Official Wintun archive checksum mismatch.' }
$release = Invoke-RestMethod -Uri 'https://api.github.com/repos/xjasonlyu/tun2socks/releases/tags/v2.6.0' -Headers @{ 'User-Agent'='USBCellLink-AssetStaging' }
$asset = @($release.assets | Where-Object name -eq 'tun2socks-windows-amd64.zip')
if ($asset.Count -ne 1 -or $asset[0].browser_download_url -ne 'https://github.com/xjasonlyu/tun2socks/releases/download/v2.6.0/tun2socks-windows-amd64.zip') { throw 'Expected official tun2socks release asset was not found.' }
if ($asset[0].digest -match '^sha256:([0-9a-fA-F]{64})$') { $expected = $Matches[1] }
elseif ($TunArchiveSha256 -match '^[0-9a-fA-F]{64}$') { $expected = $TunArchiveSha256 }
else { throw 'This release lacks an API SHA256 digest. Supply a separately verified publisher archive hash with -TunArchiveSha256; unverified binaries will not be staged.' }
$tunZip = Join-Path $staging 'tun2socks.zip'
Invoke-WebRequest -Uri $asset[0].browser_download_url -OutFile $tunZip -UseBasicParsing
if ((Get-FileHash -LiteralPath $tunZip -Algorithm SHA256).Hash -ne $expected) { throw 'tun2socks archive checksum mismatch.' }
Expand-Archive -LiteralPath $wintunZip -DestinationPath (Join-Path $staging 'wintun')
Expand-Archive -LiteralPath $tunZip -DestinationPath (Join-Path $staging 'tun2socks')
$dll = Join-Path $staging 'wintun\wintun\bin\amd64\wintun.dll'
if ((Get-AuthenticodeSignature -LiteralPath $dll).Status -ne 'Valid') { throw 'Wintun DLL signature did not validate.' }
$exe = @(Get-ChildItem -LiteralPath (Join-Path $staging 'tun2socks') -Recurse -Filter '*.exe')
if ($exe.Count -ne 1) { throw 'Unexpected tun2socks archive contents.' }
$wintunLicenses = @(Get-ChildItem -LiteralPath (Join-Path $staging 'wintun') -Recurse -File | Where-Object { $_.Name -match '^COPYING|^LICENSE' })
if ($wintunLicenses.Count -eq 0) { throw 'The official Wintun bundle did not contain its license.' }
$tunLicense = Join-Path $staging 'tun2socks-LICENSE.txt'
Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/xjasonlyu/tun2socks/v2.6.0/LICENSE' -OutFile $tunLicense -UseBasicParsing
if ((Get-Content -LiteralPath $tunLicense -Raw) -notmatch 'Permission is hereby granted') { throw 'The tun2socks license could not be verified as expected.' }
if (Test-Path -LiteralPath $destination) { throw 'The binary directory already exists; inspect it before replacing staged dependencies.' }
New-Item -ItemType Directory -Path $destination | Out-Null
Copy-Item -LiteralPath $dll -Destination (Join-Path $destination 'wintun.dll')
Copy-Item -LiteralPath $exe[0].FullName -Destination (Join-Path $destination 'tun2socks.exe')
$licenses = Join-Path $destination 'licenses'
New-Item -ItemType Directory -Path $licenses | Out-Null
for ($i=0;$i -lt $wintunLicenses.Count;$i++) { Copy-Item -LiteralPath $wintunLicenses[$i].FullName -Destination (Join-Path $licenses ('wintun-'+$i+'-'+$wintunLicenses[$i].Name)) }
Copy-Item -LiteralPath $tunLicense -Destination (Join-Path $licenses 'tun2socks-LICENSE.txt')
@'
tun2socks 2.6.0 source: https://github.com/xjasonlyu/tun2socks/tree/v2.6.0
Wintun 0.14.1 source and signed distribution: https://www.wintun.net/
These components retain their accompanying licenses.
'@ | Set-Content -LiteralPath (Join-Path $licenses 'SOURCES.txt') -Encoding UTF8
$files = @{}
foreach ($name in @('wintun.dll','tun2socks.exe')) { $files[$name] = (Get-FileHash -LiteralPath (Join-Path $destination $name) -Algorithm SHA256).Hash }
@{ Files=$files; WintunArchiveSha256='07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51'; TunArchiveSha256=$expected; TunVersion='2.6.0' } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $destination 'verified-assets.json') -Encoding UTF8
Write-Output 'Official assets staged and verified. No driver or network adapter was activated.'
