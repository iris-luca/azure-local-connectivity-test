#region PART 3: CLOCK =================================================================================================
# Purpose: a sign-in at Azure and at the domain is refused when the clock is wrong. Five minutes are the limit.
function Invoke-Part3 {
    $source = 'only an administrator can read it'
    if ($script:IsAdmin) { $source = ("$(& w32tm.exe /query /source)" -replace '\s+', ' ').Trim() }
    Write-Say "This node says: $([DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss')) UTC. Its time source: $source"
    $ntp = Get-NtpOffset 'time.windows.com'
    if ($null -ne $ntp) { Write-Clock $ntp 'time.windows.com' }
    else {
        $web = @(Invoke-Probe @([pscustomobject]@{ Name = 'www.msftconnecttest.com'; Port = 80; Tls = $false; Path = '/connecttest.txt' }))[0]
        if ($null -ne $web.Clock) { Write-Clock $web.Clock 'a web server of Microsoft' }
        Add-Note ('time.windows.com does not answer on port 123 (UDP). That is fine when your nodes use a time server of your own. ' +
            'Then enter it in the deployment: the resource bridge needs it too.')
        if ($null -eq $web.Clock) { Add-Note 'No clock outside could be asked, so the time of this node is not checked.' }
    }
    if ($source -match 'Local CMOS|Free-running|0x80070426') { Add-Note 'No time server is in use on this node. Its clock will drift.' 'clock' }
}
function Write-Clock([double]$Offset, [string]$Who) {
    $off = [Math]::Abs($Offset)
    $text = if ($off -lt 2) { "The clock of this node is right. It was compared with $Who." }
    else { "The clock of this node and $Who differ by $([Math]::Round($off)) seconds." }
    if ($off -gt 240) { Add-Fail $text 'clock' } elseif ($off -gt 30) { Add-Note $text 'clock' } else { Add-Ok $text }
}

# Asks a time server (NTP, UDP port 123) and gives the difference in seconds, or nothing when it does not answer.
function Get-NtpOffset([string]$Server, [int]$Port = 123) {
    foreach ($i in 1..2) {
        $sent = [DateTime]::UtcNow
        $got = Read-Ntp $Server $Port
        $back = [DateTime]::UtcNow
        if (-not $got -or $got.Length -lt 48) { continue }
        # Bytes 40 to 47: when the server answered, in seconds since 1900 and parts of a second
        $whole = ([uint64]$got[40] * 16777216) + ([uint64]$got[41] * 65536) + ([uint64]$got[42] * 256) + $got[43]
        $rest = (([uint64]$got[44] * 16777216) + ([uint64]$got[45] * 65536)) / 4294967296
        if ($whole -eq 0) { continue }
        $their = (New-Object DateTime 1900, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc)).AddSeconds($whole + $rest)
        return ($sent.AddTicks([long](($back - $sent).Ticks / 2)) - $their).TotalSeconds
    }
    return $null
}
function Read-Ntp([string]$Server, [int]$Port) {
    $udp = New-Object System.Net.Sockets.UdpClient
    $ask = New-Object byte[] 48
    $ask[0] = 0x23                                         # version 4, client
    try {
        $udp.Client.ReceiveTimeout = 3000
        $udp.Connect($Server, $Port)
        $null = $udp.Send($ask, 48)
        $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        return $udp.Receive([ref]$from)
    }
    catch { return $null }                                 # only the network can fail in here: no answer
    finally { $udp.Dispose() }
}
#endregion
