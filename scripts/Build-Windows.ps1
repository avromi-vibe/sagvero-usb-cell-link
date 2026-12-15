param([string]$AndroidApk)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
if (-not $AndroidApk) { $AndroidApk=Join-Path $root 'USB-Cell-Link-Internet.apk' }
if (-not (Test-Path -LiteralPath $AndroidApk)) { throw 'Build the Android app with tools/build.ps1 first, or pass -AndroidApk.' }
$bin=Join-Path $root 'adapter\bin'
if (-not (Test-Path "$bin\verified-assets.json")) { throw 'Stage official dependencies with adapter/Stage-Assets.ps1 first.' }
$manifest=Get-Content "$bin\verified-assets.json" -Raw|ConvertFrom-Json
foreach($name in @('tun2socks.exe','wintun.dll')) {
 if((Get-FileHash -LiteralPath (Join-Path $bin $name) -Algorithm SHA256).Hash -ne $manifest.Files.PSObject.Properties[$name].Value){throw "Dependency hash mismatch: $name"}
}
if((Get-AuthenticodeSignature "$bin\wintun.dll").Status -ne 'Valid'){throw 'Official Wintun signature did not validate.'}
$build=Join-Path $root ('work\windows-build-'+[guid]::NewGuid().ToString('N'))
$payload=Join-Path $build 'payload'
$dist=Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $payload,$dist|Out-Null
function Stage([string]$Relative) {
 $source=Join-Path $root $Relative;$destination=Join-Path $payload $Relative
 New-Item -ItemType Directory -Force -Path (Split-Path $destination -Parent)|Out-Null
 Copy-Item -LiteralPath $source -Destination $destination
}
foreach($file in @('USB Cell Link Installed.ps1','USB Cell Link Installed.cmd','USB Cell Link Adapter.cmd','TaskbarIdentity.cs')){Stage "windows\$file"}
foreach($file in @('Start-Adapter.ps1','Launch-Adapter.ps1','DnsRelay.cs','JobGuard.cs')){Stage "adapter\$file"}
foreach($file in @('DebugClient.cs','DebugIdentity.cs','ConnectionProbe.cs','InternetHealthMonitor.cs')){Stage "temporary\windows\$file"}
foreach($file in @('DirectUsb.cs','SharingBridge.cs','SocksGateway.cs')){Stage "direct-usb\windows\$file"}
foreach($file in @('sagvero-usb.png','sagvero-usb.ico','sagvero-wordmark.png')){Stage "assets\$file"}
Copy-Item -LiteralPath $bin -Destination (Join-Path $payload 'adapter\bin') -Recurse
Copy-Item -LiteralPath $AndroidApk -Destination (Join-Path $payload 'USB-Cell-Link-Internet.apk')
Copy-Item -LiteralPath "$root\installer\Uninstall.ps1" -Destination $payload
$csc=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if(-not(Test-Path $csc)){throw '.NET Framework 4 compiler for Windows x64 is required.'}
function Compile([string[]]$Options) { & $csc /nologo @Options; if($LASTEXITCODE-ne0){throw 'C# compilation failed.'} }
$icon="/win32icon:$root\assets\sagvero-usb.ico"
$admin="/win32manifest:$root\installer\admin.manifest"
Compile @('/target:winexe',$icon,"/out:$payload\USBCellLink.exe",'/reference:System.Windows.Forms.dll',"$root\installer\Launcher.cs")
Compile @('/target:exe','/platform:x64',"/out:$payload\SagveroUSBCellLinkService.exe",'/reference:System.ServiceProcess.dll',"$root\service\Broker.cs")
Compile @('/target:winexe','/platform:x64',$admin,$icon,"/out:$payload\SagveroUSBCellLinkUninstall.exe","$root\installer\Uninstall.cs")
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip=Join-Path $build 'payload.zip'
[IO.Compression.ZipFile]::CreateFromDirectory($payload,$zip)
Compile @('/target:winexe','/platform:x64',$admin,$icon,"/out:$dist\USB-Cell-Link-Setup.exe",'/reference:System.ServiceProcess.dll','/reference:System.Windows.Forms.dll','/reference:System.IO.Compression.dll','/reference:System.IO.Compression.FileSystem.dll','/reference:Microsoft.CSharp.dll',"/resource:$zip,payload.zip","$root\installer\Setup.cs","$root\windows\TaskbarIdentity.cs")
Write-Output "Built $dist\USB-Cell-Link-Setup.exe. No installation or network changes were performed."
