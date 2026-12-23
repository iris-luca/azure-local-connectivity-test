#region ASKING A DNS SERVER ===========================================================================================
# A small DNS client of its own. Windows shows only the end of an answer. This one also shows at which name of a chain the
# answer breaks, which zone said no, and who holds that zone: that is what the DNS team needs to know. It asks as Windows
# does: over UDP, and over TCP when an answer is too long for UDP. It only asks, and it uses no memory of Windows.
$DnsType = @{ A = 1; CNAME = 5; SOA = 6; SRV = 33 }
$DnsCode = @{ 0 = 'NOERROR'; 1 = 'FORMERR'; 2 = 'SERVFAIL'; 3 = 'NXDOMAIN'; 4 = 'NOTIMP'; 5 = 'REFUSED' }
$KnownAsk = @{ Name = '127.in-addr.arpa'; Type = 'SOA' }   # every DNS server knows this by itself, also when it finds out nothing else
$DnsWait = 2000, 3000, 5000                   # how long to wait for an answer: the first time, the second, the third
$DnsMute = 'silent', 'closed', 'noway'        # the states of a server that says nothing at all
$DnsPort = @{}                                # the checks of this script let a server listen on another port than 53
function Get-DnsPort([string]$Server) { if ($DnsPort[$Server]) { return $DnsPort[$Server] }; return 53 }

# A question as the bytes that go over the network. Unchecked = the server shall not check signatures (DNSSEC).
function New-DnsAsk($Ask, [int]$Id) {
    $bytes = New-Object System.Collections.Generic.List[byte]
    foreach ($x in ($Id -shr 8), ($Id -band 255), 1, $(if ($Ask.Unchecked) { 16 } else { 0 }), 0, 1, 0, 0, 0, 0, 0, 0) { $bytes.Add([byte]$x) }
    foreach ($label in $Ask.Name.TrimEnd('.').Split('.')) {
        $text = [System.Text.Encoding]::UTF8.GetBytes($label)
        $bytes.Add([byte]$text.Length)
        $bytes.AddRange($text)
    }
    foreach ($x in 0, 0, $DnsType[$Ask.Type], 0, 1) { $bytes.Add([byte]$x) }
    return , $bytes.ToArray()
}

# One name out of an answer. A name can point to an earlier place in the same answer; a ring of such pointers is an error. So is a
# name that is too long, or one with other characters than letters, digits, - and _: these texts go into commands that somebody
# copies. Loose = the name is only shown, so every such character turns into a question mark.
function Read-DnsName([byte[]]$Data, [int]$At, [switch]$Loose) {
    $labels = @()
    $next = -1
    $jumps = 0
    $size = 0
    while ($true) {
        if ($At -ge $Data.Length) { throw 'the answer is cut' }
        $n = [int]$Data[$At]
        if ($n -eq 0) { $At++; break }
        if ($n -ge 192) {
            if ($next -lt 0) { $next = $At + 2 }
            $At = 256 * ($n - 192) + $Data[$At + 1]
            $jumps++
            if ($jumps -gt 40) { throw 'the names of the answer run in a ring' }
            continue
        }
        $size += $n + 1
        if ($n -gt 63 -or $size -gt 254 -or $At + $n -ge $Data.Length) { throw 'the answer holds a name that is too long' }
        $label = [System.Text.Encoding]::UTF8.GetString($Data, $At + 1, $n)
        $plain = $label -replace '[^\p{L}\p{N}_-]', '?'
        if (-not $Loose -and $plain -ne $label) { throw 'the answer holds a name with characters that no name has' }
        $labels += $plain
        $At += $n + 1
    }
    return @{ Name = ($labels -join '.').ToLowerInvariant(); Next = $(if ($next -ge 0) { $next } else { $At }) }
}

# One row of an answer: a name, its kind, how many seconds it may be remembered, and its value as text.
function Read-DnsRow([byte[]]$Data, [int]$At) {
    $n = Read-DnsName $Data $At
    $At = $n.Next
    if ($At + 10 -gt $Data.Length) { throw 'the answer is cut' }
    $type = 256 * $Data[$At] + $Data[$At + 1]
    $ttl = [long]16777216 * $Data[$At + 4] + 65536 * $Data[$At + 5] + 256 * $Data[$At + 6] + $Data[$At + 7]
    $size = 256 * $Data[$At + 8] + $Data[$At + 9]
    $At += 10
    if ($At + $size -gt $Data.Length) { throw 'the answer is cut' }
    $value = switch ($type) {
        1 { if ($size -ne 4) { throw 'the answer holds an address of a wrong length' }; $Data[$At..($At + 3)] -join '.' }
        5 { (Read-DnsName $Data $At).Name }                          # the goal of an alias
        6 { (Read-DnsName $Data $At -Loose).Name }                   # the first server of a zone
        33 { (Read-DnsName $Data ($At + 6)).Name }
    }
    return @{ Row = @{ Part = 0; Name = $n.Name; Type = $type; Ttl = $ttl; Value = "$value" }; Next = $At + $size }
}

# An answer, taken apart. Own = the server holds the zone itself. Looks = it looks names up for others. Cut = too long for UDP.
# Rows of part 1 are the answer, part 2 says who is responsible, part 3 holds additions: some filters name their list there.
function Read-DnsReply([byte[]]$Data) {
    if ($Data.Length -lt 12) { throw 'the answer is too short' }
    $r = @{ Id = 256 * $Data[0] + $Data[1]; Own = [bool]($Data[2] -band 4); Cut = [bool]($Data[2] -band 2); Looks = [bool]($Data[3] -band 128)
        Code = "$($DnsCode[[int]($Data[3] -band 15)])"; Name = ''; Rows = @() }
    if (-not $r.Code) { $r.Code = "code $($Data[3] -band 15)" }
    $at = 12
    if (256 * $Data[4] + $Data[5]) { $n = Read-DnsName $Data $at; $r.Name = $n.Name; $at = $n.Next + 4 }
    if ($r.Cut) { return $r }
    $parts = @(1) * (256 * $Data[6] + $Data[7]) + @(2) * (256 * $Data[8] + $Data[9]) + @(3) * (256 * $Data[10] + $Data[11])
    if ($parts.Count -gt 3000) { throw 'the answer holds too many rows' }
    foreach ($part in $parts) {
        try { $one = Read-DnsRow $Data $at } catch { if ($part -eq 3) { break }; throw }
        $one.Row.Part = $part
        $r.Rows += $one.Row
        $at = $one.Next
    }
    return $r
}

# Asks one server many questions at the same time, over UDP. A question without an answer is asked again, twice. One result
# for every question, in the same order. State: answer, silent (nobody answers), closed (no DNS server listens there), noway
# (this computer has no route to it) or broken (an answer came that nobody can read). Ms = from the first question to the answer.
function Send-DnsList([string]$Server, $Asks, [int[]]$Wait = $DnsWait) {
    $Asks = @($Asks)
    $out = @(foreach ($a in $Asks) { @{ Server = $Server; Name = $a.Name; Type = $a.Type; State = 'silent'; Reply = $null; Ms = 0; Way = 'UDP' } })
    $first = Get-Random -Minimum 1 -Maximum 30000
    $todo = New-Object System.Collections.Queue
    for ($i = 0; $i -lt $Asks.Count; $i++) { $todo.Enqueue(@{ No = $i; Try = 0; Born = -1; At = 0 }) }
    $open = @{}
    $heard = $false
    $shut = 0
    $time = [System.Diagnostics.Stopwatch]::StartNew()
    $udp = New-Object System.Net.Sockets.UdpClient -ArgumentList ([System.Net.IPAddress]$Server).AddressFamily
    try {
        try { $udp.Connect($Server, (Get-DnsPort $Server)) } catch { foreach ($o in $out) { $o.State = 'noway' }; return , $out }
        while ($todo.Count -or $open.Count) {
            while ($todo.Count -and $open.Count -lt 25) {
                $one = $todo.Dequeue()
                $one.At = $time.ElapsedMilliseconds
                if ($one.Born -lt 0) { $one.Born = $one.At }
                $bytes = New-DnsAsk $Asks[$one.No] ($first + $one.No)
                $open[$first + $one.No] = $one
                try { $null = $udp.Send($bytes, $bytes.Length) } catch { $shut++ }
            }
            if ($udp.Client.Poll(20000, [System.Net.Sockets.SelectMode]::SelectRead)) {
                $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
                try { $data = $udp.Receive([ref]$from) }
                catch { $shut++; if ($shut -ge 3 -and -not $heard) { foreach ($o in $out) { $o.State = 'closed' }; break }; continue }
                if ($data.Length -lt 2) { continue }
                $id = 256 * $data[0] + $data[1]
                $one = $open[$id]
                if (-not $one) { continue }                          # a second answer to the same question
                $heard = $true
                $open.Remove($id)
                $o = $out[$one.No]
                $o.Ms = $time.ElapsedMilliseconds - $one.Born
                try { $o.Reply = Read-DnsReply $data; $o.State = 'answer' } catch { $o.State = 'broken' }
                continue
            }
            foreach ($id in @($open.Keys)) {
                $one = $open[$id]
                if ($time.ElapsedMilliseconds - $one.At -lt $Wait[$one.Try]) { continue }
                $open.Remove($id)
                if ($one.Try + 1 -lt $Wait.Count) { $one.Try++; $todo.Enqueue($one) }
                elseif (-not $heard) { $todo.Clear(); $open.Clear(); break }       # a dead server is not asked a hundred times
            }
        }
    }
    finally { $udp.Close() }
    return , $out
}

# One question over TCP, as Windows asks when an answer is too long for UDP.
function Send-DnsTcp([string]$Server, $Ask, [int]$Wait = 4000) {
    $o = @{ Server = $Server; Name = $Ask.Name; Type = $Ask.Type; State = 'silent'; Reply = $null; Ms = 0; Way = 'TCP' }
    $time = [System.Diagnostics.Stopwatch]::StartNew()
    $tcp = New-Object System.Net.Sockets.TcpClient -ArgumentList ([System.Net.IPAddress]$Server).AddressFamily
    try {
        if (-not $tcp.ConnectAsync($Server, (Get-DnsPort $Server)).Wait($Wait)) { return $o }
        $stream = $tcp.GetStream()
        $stream.ReadTimeout = $Wait
        $bytes = New-DnsAsk $Ask (Get-Random -Minimum 1 -Maximum 60000)
        $all = [byte[]](@(($bytes.Length -shr 8), ($bytes.Length -band 255)) + $bytes)
        $stream.Write($all, 0, $all.Length)
        $head = Read-Bytes $stream 2
        $o.Reply = Read-DnsReply (Read-Bytes $stream (256 * $head[0] + $head[1]))
        $o.State = 'answer'
    }
    catch {
        $e = $_.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        if ($e -is [System.Net.Sockets.SocketException] -and "$($e.SocketErrorCode)" -eq 'ConnectionRefused') { $o.State = 'closed' }
    }
    finally { $tcp.Dispose(); $o.Ms = $time.ElapsedMilliseconds }
    return $o
}
function Read-Bytes($Stream, [int]$Count) {
    $data = New-Object byte[] $Count
    $have = 0
    while ($have -lt $Count) {
        $n = $Stream.Read($data, $have, $Count - $have)
        if ($n -le 0) { throw 'the connection was closed in the middle of an answer' }
        $have += $n
    }
    return , $data
}

# Many questions to one server, the long answers over TCP as well. State 'cut' = the answer is too long for UDP, and TCP does not work.
function Send-DnsAsk([string]$Server, $Asks, [int[]]$Wait = $DnsWait) {
    $out = Send-DnsList $Server $Asks $Wait
    $dead = $false
    for ($i = 0; $i -lt $out.Count; $i++) {
        if ($out[$i].State -ne 'answer' -or -not $out[$i].Reply.Cut) { continue }
        $tcp = if ($dead) { @{ State = 'silent' } } else { Send-DnsTcp $Server @($Asks)[$i] }
        if ($tcp.State -eq 'answer') { $out[$i] = $tcp } else { $dead = $true; $out[$i].State = 'cut' }
    }
    return , $out
}

# The same over HTTPS (port 443), for public DNS servers: many networks let only their own DNS servers use port 53. An answer
# counts only when the certificate is a public one. So nobody on the way can change it.
function Send-DnsWeb([string]$Server, $Asks, [int]$Seconds = $TimeoutSeconds) {
    $TimeoutSeconds = [Math]::Min($Seconds, $TimeoutSeconds)                          # Invoke-Probe takes its limit from here
    $Asks = @($Asks)
    $latin = [System.Text.Encoding]::GetEncoding(28591)
    $list = @(foreach ($a in $Asks) {
            $q = [Convert]::ToBase64String((New-DnsAsk $a 0)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
            [pscustomobject]@{ Name = $Server; Port = 443; Tls = $true; Path = "/dns-query?dns=$q"; Once = $true }
        })
    $said = @(Invoke-Probe $list)
    $out = @(for ($i = 0; $i -lt $Asks.Count; $i++) {
            $o = @{ Server = $Server; Name = $Asks[$i].Name; Type = $Asks[$i].Type; State = 'silent'; Reply = $null; Ms = 0; Way = 'HTTPS' }
            $right = $said[$i].Status -eq 200 -and $said[$i].Headers['content-type'] -match '^application/dns' -and (Get-CertificateKind $said[$i]) -eq 'public'
            if ($right) { try { $o.Reply = Read-DnsReply ($latin.GetBytes($said[$i].Body)); $o.State = 'answer' } catch { $o.State = 'broken' } }
            $o
        })
    return , $out
}
#endregion
