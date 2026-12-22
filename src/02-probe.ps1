#region ONE ADDRESS, STEP BY STEP =====================================================================================
# The heart of the script. One address is tried as a program tries it, and the first step that fails is the answer:
#   name    the DNS servers turn the name into addresses
#   port    the firewall lets the connection through
#   proxy   the proxy opens the way (only with a proxy)
#   tls     both sides agree on the encryption, and the certificate is the genuine one
#   answer  the server answers the request
# This text runs in many threads at the same time. It takes nothing from outside and changes nothing.
$ProbeCode = {
    param([string]$Name, [int]$Port, [bool]$Tls, [string]$Path, [string]$Proxy, [int]$Seconds, [int]$AnswerSeconds)
    $r = @{ Name = $Name; Port = $Port; Step = 'name'; Code = ''; Error = ''; Ips = @(); Shut = @(); Ms = @{}; Proxy = $Proxy
        ProxyStatus = 0; Tls = ''; Trust = ''; ChainStatus = ''; Chain = @(); Status = 0; Headers = @{}; Body = ''; Clock = $null }
    $wait = $Seconds * 1000
    $latin = [System.Text.Encoding]::GetEncoding(28591)          # one character for every byte
    $time = [System.Diagnostics.Stopwatch]::StartNew()
    $open = New-Object System.Collections.ArrayList

    # Reads from the line until the head of the answer and a first piece of its body are here.
    function Read-Answer($Stream, [bool]$HeadOnly) {
        $data = New-Object System.IO.MemoryStream
        $piece = New-Object byte[] 8192
        while ($data.Length -lt 65536) {
            try { $n = $Stream.Read($piece, 0, $piece.Length) }
            catch { if ($latin.GetString($data.ToArray()).Contains("`r`n`r`n")) { break }; throw }     # the answer is here, only its end is not
            if ($n -le 0) { break }
            $data.Write($piece, 0, $n)
            $text = $latin.GetString($data.ToArray())
            $end = $text.IndexOf("`r`n`r`n")
            if ($end -ge 0 -and ($HeadOnly -or $text.Length -gt $end + 2048)) { break }
            if ($end -ge 0 -and $text -match '(?im)^Content-Length:\s*(\d+)' -and $text.Length -ge $end + 4 + [int]$Matches[1]) { break }
        }
        return $latin.GetString($data.ToArray())
    }
    function Send-Text($Stream, [string]$Text) {
        $bytes = [System.Text.Encoding]::ASCII.GetBytes($Text)
        $Stream.Write($bytes, 0, $bytes.Length)
        $Stream.Flush()
    }

    try {
        # ---- the name. With a proxy, only the name of the proxy is looked up here: the proxy looks up the others itself.
        $goal = $Name; $goalPort = $Port
        if ($Proxy) { $goal = ([uri]$Proxy).Host; $goalPort = ([uri]$Proxy).Port }
        $ask = [System.Net.Dns]::GetHostAddressesAsync($goal)
        if (-not $ask.Wait($wait + 5000)) { throw (New-Object System.TimeoutException 'the DNS servers gave no answer in time') }
        $all = @($ask.Result)
        $use = @($all | Where-Object { "$($_.AddressFamily)" -eq 'InterNetwork' })
        if (-not $use.Count) { $use = $all }
        $r.Ips = @($all | ForEach-Object { "$_" })
        $r.Ms.name = $time.ElapsedMilliseconds

        # ---- the port. Up to four addresses of the name are tried at once, because a firewall may let only some of them through.
        $r.Step = 'port'; $time.Restart()
        $tries = @(foreach ($ip in @($use | Select-Object -First 4)) {
                $client = New-Object System.Net.Sockets.TcpClient($ip.AddressFamily)
                $null = $open.Add($client)
                @{ Ip = "$ip"; Client = $client; Task = $client.ConnectAsync($ip, $goalPort) }
            })
        while ($time.ElapsedMilliseconds -lt $wait) {
            $busy = @($tries | Where-Object { -not $_.Task.IsCompleted })
            $good = @($tries | Where-Object { "$($_.Task.Status)" -eq 'RanToCompletion' })
            if (-not $busy.Count) { break }
            if ($good.Count -and $time.ElapsedMilliseconds -gt 3000) { break }
            Start-Sleep -Milliseconds 20
        }
        $good = @($tries | Where-Object { "$($_.Task.Status)" -eq 'RanToCompletion' })
        $r.Shut = @($tries | Where-Object { "$($_.Task.Status)" -ne 'RanToCompletion' } | ForEach-Object { $_.Ip })
        if (-not $good.Count) {
            $bad = @($tries | Where-Object { $_.Task.IsFaulted })
            if ($bad.Count) { throw $bad[0].Task.Exception }
            throw (New-Object System.TimeoutException "no answer within $Seconds seconds")
        }
        $tcp = $good[0].Client
        $tcp.ReceiveTimeout = $wait; $tcp.SendTimeout = $wait
        $stream = $tcp.GetStream()
        $r.Ms.port = $time.ElapsedMilliseconds

        # ---- the proxy. For port 443 it is asked to open a way to the address (CONNECT).
        if ($Proxy -and $Tls) {
            $r.Step = 'proxy'; $time.Restart()
            Send-Text $stream "CONNECT ${Name}:$Port HTTP/1.1`r`nHost: ${Name}:$Port`r`nUser-Agent: AzLocalConnectivity/1.0`r`n`r`n"
            $text = Read-Answer $stream $true
            if ($text -match '^HTTP/\d\.\d (\d{3})') { $r.ProxyStatus = [int]$Matches[1] }
            $r.Ms.proxy = $time.ElapsedMilliseconds
            if ($r.ProxyStatus -ne 200) { throw "the proxy answered: $(($text -split "`r?`n")[0])" }
        }

        # ---- the encryption. Every certificate is taken, also a wrong one, so that the script can say whose it is.
        if ($Tls) {
            $r.Step = 'tls'; $time.Restart()
            $seen = @{ Trust = ''; Status = ''; Chain = @() }
            $look = {
                param($sender, $certificate, $chain, $errors)
                $seen.Trust = "$errors"
                $seen.Status = @($chain.ChainStatus | ForEach-Object { "$($_.Status)" }) -join ', '
                $seen.Chain = @($chain.ChainElements | ForEach-Object {
                        @{ Subject = $_.Certificate.Subject; Issuer = $_.Certificate.Issuer; Thumb = $_.Certificate.Thumbprint
                            From = $_.Certificate.NotBefore.ToUniversalTime(); To = $_.Certificate.NotAfter.ToUniversalTime() } })
                return $true
            }.GetNewClosure()
            $ssl = New-Object System.Net.Security.SslStream($stream, $false, [System.Net.Security.RemoteCertificateValidationCallback]$look)
            $null = $open.Add($ssl)
            try { $ssl.AuthenticateAsClient($Name, $null, [System.Security.Authentication.SslProtocols]::Tls12, $false) }
            finally { $r.Trust = $seen.Trust; $r.ChainStatus = $seen.Status; $r.Chain = $seen.Chain }
            $r.Tls = "$($ssl.SslProtocol)"
            $stream = $ssl
            $r.Ms.tls = $time.ElapsedMilliseconds
        }

        # ---- the answer.
        $r.Step = 'answer'; $time.Restart()
        $tcp.ReceiveTimeout = $AnswerSeconds * 1000
        $what = $Path
        if ($Proxy -and -not $Tls) { $what = "http://${Name}:$Port$Path" }
        Send-Text $stream "GET $what HTTP/1.1`r`nHost: $Name`r`nUser-Agent: AzLocalConnectivity/1.0`r`nAccept: */*`r`nConnection: close`r`n`r`n"
        $text = Read-Answer $stream $false
        $r.Ms.answer = $time.ElapsedMilliseconds
        if ($text -notmatch '^HTTP/\d\.\d (\d{3})') { throw 'the connection was closed without an answer' }
        $r.Status = [int]$Matches[1]
        $end = $text.IndexOf("`r`n`r`n"); if ($end -lt 0) { $end = $text.Length }
        foreach ($line in ($text.Substring(0, $end) -split "`r`n" | Select-Object -Skip 1)) {
            $cut = $line.IndexOf(':')
            if ($cut -gt 0) { $r.Headers[$line.Substring(0, $cut).Trim().ToLowerInvariant()] = $line.Substring($cut + 1).Trim() }
        }
        if ($text.Length -gt $end + 4) { $r.Body = $text.Substring($end + 4, [Math]::Min(2048, $text.Length - $end - 4)) }
        if ($r.Headers['date']) {
            $when = [DateTimeOffset]::MinValue
            $style = [Globalization.DateTimeStyles]::AssumeUniversal
            if ([DateTimeOffset]::TryParse($r.Headers['date'], [Globalization.CultureInfo]::InvariantCulture, $style, [ref]$when)) {
                $r.Clock = [Math]::Round(([DateTime]::UtcNow - $when.UtcDateTime).TotalSeconds)
            }
        }
        $r.Step = 'done'
    }
    catch {
        # The number of the error says more than its text, and it is the same in every language of Windows.
        $e = $_.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        $r.Error = "$($e.Message)" -replace '\s+', ' '
        if ($e -is [System.Net.Sockets.SocketException]) { $r.Code = "$($e.SocketErrorCode)" }
        elseif ($e -is [System.ComponentModel.Win32Exception]) { $r.Code = 'Win32 0x{0:X8}' -f $e.NativeErrorCode }
        elseif ($e -is [System.TimeoutException]) { $r.Code = 'TimedOut' }
        else { $r.Code = $e.GetType().Name }
    }
    finally { foreach ($x in $open) { try { $x.Dispose() } catch { $null = $_ } } }
    return $r
}

# Tries many addresses at the same time, and those that failed once more. What fails twice is a fault and no accident.
function Invoke-Probe($List, [string]$Way = $script:Way) {
    $first = @(Invoke-ProbeRound $List $Way)
    $again = @(for ($i = 0; $i -lt $first.Count; $i++) {
            if (($first[$i].Step -ne 'done' -or $first[$i].Status -eq 503) -and -not @($List)[$i].Once) { $i }
        })
    if ($again.Count) {
        $second = @(Invoke-ProbeRound @($again | ForEach-Object { @($List)[$_] }) $Way)
        for ($n = 0; $n -lt $again.Count; $n++) { $first[$again[$n]] = $second[$n] }
    }
    return $first
}
function Invoke-ProbeRound($List, [string]$Way) {
    $pool = [runspacefactory]::CreateRunspacePool(1, 16)
    $pool.Open()
    try {
        $jobs = @(foreach ($a in @($List)) {
                $shell = [powershell]::Create()
                $shell.RunspacePool = $pool
                $null = $shell.AddScript($ProbeCode.ToString()).AddArgument($a.Name).AddArgument($a.Port).AddArgument($a.Tls).AddArgument($a.Path)
                $null = $shell.AddArgument($Way).AddArgument($TimeoutSeconds).AddArgument($(if ($a.Answer) { $a.Answer } else { 2 * $TimeoutSeconds }))
                @{ Shell = $shell; Run = $shell.BeginInvoke() }
            })
        foreach ($job in $jobs) { @($job.Shell.EndInvoke($job.Run))[-1]; $job.Shell.Dispose() }
    }
    finally { $pool.Close(); $pool.Dispose() }
}
#endregion
