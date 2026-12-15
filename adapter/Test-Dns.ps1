$ErrorActionPreference='Stop'
Add-Type -Path (Join-Path $PSScriptRoot 'DnsRelay.cs')
$unused=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
$unused.Start();$closedPort=$unused.LocalEndpoint.Port;$unused.Stop()
$dns=[UsbCellLink.DnsRelay]::new('127.0.0.1',$closedPort,0)
$query=[byte[]](0x12,0x34,1,0,0,1,0,0,0,0,0,0,1,97,0,0,1,0,1)
try {
    $udp=[Net.Sockets.UdpClient]::new();$udp.Client.ReceiveTimeout=5000
    try {
        [void]$udp.Send($query,$query.Length,'127.0.0.1',$dns.Port)
        $remote=[Net.IPEndPoint]::new([Net.IPAddress]::Any,0)
        $reply=$udp.Receive([ref]$remote)
        if($reply[0]-ne0x12-or$reply[1]-ne0x34-or($reply[3]-band15)-ne2){throw 'Invalid UDP DNS failure reply'}
    } finally {$udp.Dispose()}
    $tcp=[Net.Sockets.TcpClient]::new('127.0.0.1',$dns.Port)
    try {
        $tcp.ReceiveTimeout=5000;$stream=$tcp.GetStream()
        $stream.Write([byte[]](0,$query.Length),0,2);$stream.Write($query,0,$query.Length)
        $size=($stream.ReadByte()-shl8)-bor$stream.ReadByte()
        $reply=New-Object byte[] $size;$position=0
        while($position-lt$size){$n=$stream.Read($reply,$position,$size-$position);if($n-le0){throw 'Truncated TCP DNS reply'};$position+=$n}
        if($reply[0]-ne0x12-or$reply[1]-ne0x34-or($reply[3]-band15)-ne2){throw 'Invalid TCP DNS failure reply'}
    } finally {$tcp.Dispose()}
    Write-Output 'PASS UDP and TCP DNS preserve query IDs and report upstream failure; no external connection or adapter used.'
} finally {$dns.Dispose()}
