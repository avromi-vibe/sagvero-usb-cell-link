$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
[void][Windows.Forms.MessageBox]::Show('Open Sagvero USB Cell Link and click Connect. The installed Windows service handles the network adapter. If the service is missing, run the updated Windows installer.','Sagvero USB Cell Link')
