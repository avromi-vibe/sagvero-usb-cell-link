$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
Add-Type -AssemblyName System.Windows.Forms
Add-Type -Path (Join-Path $root 'windows\TaskbarIdentity.cs')
[UsbCellLink.TaskbarIdentity]::SetProcessIdentity()
$testRoot=Join-Path (Split-Path (Split-Path $root -Parent) -Parent) 'work\taskbar-identity-test'
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
$shortcut=Join-Path $testRoot ('test-'+[guid]::NewGuid().ToString('N')+'.lnk')
$launcher=Join-Path $root 'USBCellLink.exe'
$icon=Join-Path $root 'assets\sagvero-usb.ico'
$shell=New-Object -ComObject WScript.Shell
$link=$shell.CreateShortcut($shortcut);$link.TargetPath=$launcher;$link.IconLocation=$icon+',0';$link.WorkingDirectory=$root;$link.Save()
$form=[Windows.Forms.Form]::new()
try {
 [UsbCellLink.TaskbarIdentity]::SetShortcutIdentity($shortcut)
 if([UsbCellLink.TaskbarIdentity]::GetShortcutAppId($shortcut) -ne 'Sagvero.USBCellLink'){throw 'Shortcut identity did not persist.'}
 $reloaded=$shell.CreateShortcut($shortcut)
 if($reloaded.TargetPath -ne $launcher -or $reloaded.IconLocation -ne ($icon+',0') -or $reloaded.WorkingDirectory -ne $root){throw 'Shortcut metadata was changed.'}
 [UsbCellLink.TaskbarIdentity]::SetWindowIdentity($form.Handle,$launcher)
 if([UsbCellLink.TaskbarIdentity]::GetWindowAppId($form.Handle) -ne 'Sagvero.USBCellLink'){throw 'Window identity mismatch.'}
 if([UsbCellLink.TaskbarIdentity]::GetWindowRelaunchCommand($form.Handle) -ne ('"'+$launcher+'"')){throw 'Window relaunch target mismatch.'}
 if([UsbCellLink.TaskbarIdentity]::GetWindowIconResource($form.Handle) -ne ($launcher+',0')){throw 'Window icon source mismatch.'}
 'PASS real shortcut identity roundtrip preserves target/icon; window identity, relaunch target and icon match launcher.'
} finally {
 $form.Dispose()
 foreach($item in @($link,$reloaded,$shell)){if($item){[void][Runtime.InteropServices.Marshal]::ReleaseComObject($item)}}
 if(Test-Path -LiteralPath $shortcut){Remove-Item -LiteralPath $shortcut}
}
