$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
foreach($file in Get-ChildItem -LiteralPath $root -Recurse -Filter '*.ps1' | Where-Object FullName -NotMatch '[\\/]work[\\/]') {
 $tokens=$null;$errors=$null
 [Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$errors)|Out-Null
 if($errors.Count){throw ($errors|Out-String)}
}
$runtime=@('direct-usb/windows/DirectUsb.cs','direct-usb/windows/SharingBridge.cs','direct-usb/windows/SocksGateway.cs','temporary/windows/DebugClient.cs','temporary/windows/DebugIdentity.cs','temporary/windows/ConnectionProbe.cs','temporary/windows/InternetHealthMonitor.cs','windows/TaskbarIdentity.cs','adapter/DnsRelay.cs','adapter/JobGuard.cs')
Add-Type -Path @($runtime|ForEach-Object{Join-Path $root $_}) -ReferencedAssemblies System.dll,System.Core.dll,System.Security.dll,System.Numerics.dll
Add-Type -Path (Join-Path $root 'service\Broker.cs') -ReferencedAssemblies System.dll,System.Core.dll,System.ServiceProcess.dll
Write-Output 'PASS: PowerShell scripts parse; Windows runtime and broker compile. No installation, downloads, or network changes.'
