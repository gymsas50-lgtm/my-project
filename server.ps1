$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$site = Join-Path $PSScriptRoot 'site'
$remoteBase = 'https://raw.githubusercontent.com/gymsas50-lgtm/my-project/main/site/'
$script:lastCheck = Get-Date
function Version { try { (Get-Content (Join-Path $site 'version.json') -Raw | ConvertFrom-Json).version } catch { 'unknown' } }
function Update-Site {
    $script:lastCheck = Get-Date
    try {
        $v = Invoke-RestMethod ($remoteBase + 'version.json?t=' + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) -TimeoutSec 5
        if ($v.version -and $v.version -ne (Version)) {
            $html = Invoke-WebRequest -UseBasicParsing ($remoteBase + 'index.html?t=' + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) -TimeoutSec 10
            if ($html.StatusCode -ne 200 -or -not $html.Content) { throw 'Invalid page' }
            $utf8 = New-Object Text.UTF8Encoding($false)
            [IO.File]::WriteAllText((Join-Path $site 'index.html.tmp'), $html.Content, $utf8)
            Move-Item (Join-Path $site 'index.html.tmp') (Join-Path $site 'index.html') -Force
            [IO.File]::WriteAllText((Join-Path $site 'version.json'), ($v | ConvertTo-Json -Compress), $utf8)
            Write-Host ('Updated: ' + $v.version) -ForegroundColor Green
        }
    } catch { Write-Host ('Update unavailable: ' + $_.Exception.Message) -ForegroundColor Yellow }
    $script:lastCheck = Get-Date
}
$listener = $null
foreach ($port in 8765..8774) {
    try { $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $port); $listener.Start(); break }
    catch { $listener = $null }
}
if (-not $listener) { throw 'Ports 8765-8774 are busy.' }
$url = 'http://localhost:' + $port + '/'
Write-Host ('MY PROJECT: ' + $url) -ForegroundColor Green
Write-Host 'Keep this window open. GitHub check interval: 2 seconds.'
Start-Process $url
try {
    while ($true) {
        if (-not $listener.Pending()) {
            if (((Get-Date) - $script:lastCheck).TotalSeconds -ge 2) { Update-Site }
            Start-Sleep -Milliseconds 30; continue
        }
        $client = $listener.AcceptTcpClient()
        try {
            $client.ReceiveTimeout = 10000; $client.SendTimeout = 10000
            $stream = $client.GetStream()
            # Browsers may open speculative connections without sending a request.
            $waitUntil = (Get-Date).AddMilliseconds(150)
            while (-not $stream.DataAvailable -and (Get-Date) -lt $waitUntil) { Start-Sleep -Milliseconds 5 }
            if (-not $stream.DataAvailable) { continue }
            $reader = New-Object IO.StreamReader($stream, [Text.Encoding]::ASCII, $false, 1024, $true)
            $first = $reader.ReadLine()
            if (-not $first) { continue }
            do { $header = $reader.ReadLine() } while ($header)
            $path = ($first.Split(' ')[1]).Split('?')[0]
            $status = '200 OK'; $type = 'text/html; charset=utf-8'
            if ($path -eq '/' -or $path -eq '/index.html') { $bytes = [IO.File]::ReadAllBytes((Join-Path $site 'index.html')) }
            elseif ($path -eq '/__version') { $bytes = [Text.Encoding]::UTF8.GetBytes((Version)); $type = 'text/plain; charset=utf-8' }
            else { $status = '404 Not Found'; $bytes = [Text.Encoding]::UTF8.GetBytes('Not found'); $type = 'text/plain' }
            $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status`r`nContent-Type: $type`r`nContent-Length: $($bytes.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n`r`n")
            $stream.Write($head,0,$head.Length); $stream.Write($bytes,0,$bytes.Length); $stream.Flush()
        } catch {
            # Closed or incomplete browser connections are safe to discard.
        }
        finally { $client.Close() }
    }
} finally { $listener.Stop() }
