param([int]$RelayPort)
$ErrorActionPreference='Stop'
Add-Type -Path (Join-Path $PSScriptRoot '..\..\direct-usb\windows\SocksGateway.cs')
$gateway=[UsbCellLink.SocksGateway]::new($RelayPort,224,3000,30000,1500)
try{[Console]::WriteLine($gateway.Port);[Console]::Out.Flush();while($null-ne($command=[Console]::ReadLine())){if($command-eq'stop'){break};[Console]::WriteLine($gateway.GetDiagnosticSummary());[Console]::Out.Flush()}}finally{$gateway.Dispose()}
