param([int]$LauncherPid)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Windows.Forms
$expected=Join-Path $env:ProgramFiles 'Sagvero\USB Cell Link'
if([IO.Path]::GetFullPath($PSScriptRoot) -ne [IO.Path]::GetFullPath($expected)){throw 'Unexpected uninstall location.'}
if([Windows.Forms.MessageBox]::Show('Remove Sagvero USB Cell Link and its background service? Close the app first.','Sagvero USB Cell Link','YesNo') -ne 'Yes'){exit}
try {
 if($LauncherPid -gt 0){Wait-Process -Id $LauncherPid -Timeout 10 -ErrorAction SilentlyContinue}
 $service=Get-Service -Name SagveroUSBCellLink -ErrorAction SilentlyContinue
 if($service){Stop-Service -Name SagveroUSBCellLink; $service.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(40)); & "$env:SystemRoot\System32\sc.exe" delete SagveroUSBCellLink | Out-Null; if($LASTEXITCODE -ne 0){throw 'Could not remove the background service.'}}
 $shortcut=Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'Sagvero USB Cell Link.lnk'
 if(Test-Path -LiteralPath $shortcut){Remove-Item -LiteralPath $shortcut}
 # Validate the complete fixed tree before recursive removal.
 foreach($item in @(Get-Item -LiteralPath $expected)+@(Get-ChildItem -LiteralPath $expected -Recurse -Force)){if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Unexpected link in installation directory.'}}
 Remove-Item -LiteralPath $expected -Recurse -Force
 Remove-Item -LiteralPath 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\SagveroUSBCellLink' -ErrorAction SilentlyContinue
 [Windows.Forms.MessageBox]::Show('Sagvero USB Cell Link was removed. Saved diagnostics were retained.','Sagvero USB Cell Link')|Out-Null
}catch{[Windows.Forms.MessageBox]::Show('Removal could not finish: '+$_.Exception.Message,'Sagvero USB Cell Link')|Out-Null}
