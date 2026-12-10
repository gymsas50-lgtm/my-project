$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$site = Join-Path $PSScriptRoot 'site'
$worker = Start-Job -ArgumentList $site -ScriptBlock {
 param($site)
 $ErrorActionPreference = 'Stop'
 [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  $script:lastCommit = ''
 $curl = (Get-Command curl.exe -ErrorAction SilentlyContinue).Source
 if (-not $curl) { Write-Output 'ERROR: curl.exe not found. Windows 10/11 with curl is required.'; return }
 function Download([string]$url,[string]$destination) {
  $errors = $destination + '.error.tmp'
  & $curl --http1.1 --fail --silent --show-error --location --connect-timeout 5 --max-time 12 --retry 1 --retry-delay 1 --header 'Cache-Control: no-cache' --header 'Connection: close' --output $destination --stderr $errors $url
  if ($LASTEXITCODE -ne 0) {
   $details = if (Test-Path $errors) { [IO.File]::ReadAllText($errors) } else { 'Network error' }
   throw ('Download failed: ' + $details.Trim())
  }
 }
 $delay = 500
 $utf8 = New-Object Text.UTF8Encoding($false)
 while ($true) {
  try {
   $nonce = [guid]::NewGuid().ToString('N')
   $refs = Join-Path $site 'refs.tmp'
   Download ('https://github.com/gymsas50-lgtm/my-project.git/info/refs?service=git-upload-pack&t=' + $nonce) $refs
   $advertisement = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($refs))
   $head = [regex]::Match($advertisement, '([0-9a-f]{40}) refs/heads/main')
   if (-not $head.Success) { throw 'Cannot read main commit' }
   $commit = $head.Groups[1].Value
   if ($commit -eq $script:lastCommit) {
    Write-Output ((Get-Date -Format 'HH:mm:ss') + ' GitHub OK | commit ' + $commit.Substring(0,7))
    Start-Sleep -Milliseconds 500
    continue
   }
   $temporary = Join-Path $site 'download.tmp'
   Download ('https://raw.githubusercontent.com/gymsas50-lgtm/my-project/' + $commit + '/site/index.html') $temporary
   $html = [IO.File]::ReadAllText($temporary)
   $match = [regex]::Match($html, 'data-version="([^"]+)"')
   if (-not $match.Success) { throw 'Missing page version' }
   $v = @{version=$match.Groups[1].Value}
   $local = try { (Get-Content (Join-Path $site 'version.json') -Raw | ConvertFrom-Json).version } catch { 'unknown' }
   if ($v.version -ne $local) {
    Move-Item $temporary (Join-Path $site 'index.html') -Force
    [IO.File]::WriteAllText((Join-Path $site 'version.json'), ($v | ConvertTo-Json -Compress), $utf8)
    Write-Output ('Updated: ' + $v.version)
   }
   $delay = 500
   $script:lastCommit = $commit
   Write-Output ((Get-Date -Format 'HH:mm:ss') + ' GitHub OK | version ' + $v.version)
  } catch {
   $delay = [Math]::Min([Math]::Max($delay * 2, 2000), 15000)
   Write-Output ((Get-Date -Format 'HH:mm:ss') + ' Update error: ' + $_.Exception.Message + ' | Retry in ' + ($delay/1000) + 's')
  }
  Start-Sleep -Milliseconds $delay
 }
}
function Version { try { (Get-Content (Join-Path $site 'version.json') -Raw | ConvertFrom-Json).version } catch { 'unknown' } }
$listener = $null
foreach ($port in 8765..8774) {
    try { $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $port); $listener.Start(); break }
    catch { $listener = $null }
}
if (-not $listener) { Stop-Job $worker; Remove-Job $worker; throw 'Ports 8765-8774 are busy.' }
$url = 'http://localhost:' + $port + '/'
Write-Host ('MY PROJECT: ' + $url) -ForegroundColor Green
Write-Host 'Keep this window open. GitHub check pause: 0.5 seconds.'
Start-Process $url
try {
    while ($true) {
        Receive-Job $worker | ForEach-Object { Write-Host $_ }
        if (-not $listener.Pending()) { Start-Sleep -Milliseconds 30; continue }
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
} finally { $listener.Stop(); Stop-Job $worker; Remove-Job $worker }
