$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$port = 5300
$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $port)
$utf8 = [System.Text.Encoding]::UTF8
$jobs = @{
  ma = @{ Name = "SIPP Mahkamah Agung"; Dir = Join-Path $root "sinkron_ma"; Bat = "SYNCRON_530.bat"; Log = "job.log"; Process = $null }
  pt = @{ Name = "SIPP Pengadilan Tinggi Tanjung Karang"; Dir = Join-Path $root "sinkron_pt"; Bat = "EXSEC_PT_II.bat"; Log = "job.log"; Process = $null }
}
function Get-RequestInfo {
  param([System.IO.StreamReader]$Reader)
  $requestLine = $Reader.ReadLine()
  if (-not $requestLine) { return $null }
  $headers = @{}
  while ($true) {
    $line = $Reader.ReadLine()
    if ($null -eq $line -or $line -eq "") { break }
    $separator = $line.IndexOf(":")
    if ($separator -gt 0) { $headers[$line.Substring(0, $separator).Trim()] = $line.Substring($separator + 1).Trim() }
  }
  $parts = $requestLine.Split(" ")
  if ($parts.Count -lt 2) { return $null }
  $method = $parts[0].ToUpperInvariant()
  $rawUrl = $parts[1]
  $path = $rawUrl
  $query = @{}
  $queryIndex = $rawUrl.IndexOf("?")
  if ($queryIndex -ge 0) {
    $path = $rawUrl.Substring(0, $queryIndex)
    $queryString = $rawUrl.Substring($queryIndex + 1)
    foreach ($pair in $queryString.Split("&", [System.StringSplitOptions]::RemoveEmptyEntries)) {
      $kv = $pair.Split("=", 2)
      $key = [System.Uri]::UnescapeDataString($kv[0])
      $value = ""
      if ($kv.Count -gt 1) { $value = [System.Uri]::UnescapeDataString($kv[1]) }
      $query[$key] = $value
    }
  }
  $body = ""
  if ($headers.ContainsKey("Content-Length")) {
    $contentLength = [int]$headers["Content-Length"]
    if ($contentLength -gt 0) {
      $buffer = New-Object char[] $contentLength
      $read = $Reader.ReadBlock($buffer, 0, $contentLength)
      if ($read -gt 0) { $body = -join $buffer[0..($read - 1)] }
    }
  }
  return @{ Method = $method; Path = $path; Query = $query; Headers = $headers; Body = $body; RawUrl = $rawUrl }
}
function Write-Response {
  param([System.Net.Sockets.TcpClient]$Client, [byte[]]$Body, [string]$ContentType = "text/plain; charset=utf-8", [int]$StatusCode = 200, [string]$StatusText = "OK")
  $stream = $Client.GetStream()
  $header = "HTTP/1.1 $StatusCode $StatusText`r`nContent-Type: $ContentType`r`nContent-Length: $($Body.Length)`r`nConnection: close`r`nCache-Control: no-store`r`n`r`n"
  $headerBytes = $utf8.GetBytes($header)
  $stream.Write($headerBytes, 0, $headerBytes.Length)
  if ($Body.Length -gt 0) { $stream.Write($Body, 0, $Body.Length) }
}
function Write-Text {
  param([System.Net.Sockets.TcpClient]$Client, [string]$Text, [string]$ContentType = "text/plain; charset=utf-8", [int]$StatusCode = 200, [string]$StatusText = "OK")
  Write-Response -Client $Client -Body ($utf8.GetBytes($Text)) -ContentType $ContentType -StatusCode $StatusCode -StatusText $StatusText
}
function Write-Json {
  param([System.Net.Sockets.TcpClient]$Client, [hashtable]$Data, [int]$StatusCode = 200, [string]$StatusText = "OK")
  Write-Text -Client $Client -Text ($Data | ConvertTo-Json -Compress -Depth 4) -ContentType "application/json; charset=utf-8" -StatusCode $StatusCode -StatusText $StatusText
}
function Get-Target {
  param([hashtable]$Query)
  if (-not $Query.ContainsKey("target")) { return $null }
  $target = $Query["target"].ToLowerInvariant()
  if (-not $jobs.ContainsKey($target)) { return $null }
  return $target
}
function Get-RecentLog {
  param([string]$Path, [int]$Lines = 80)
  if (-not (Test-Path -LiteralPath $Path)) { return @("Log belum tersedia.") }
  return @(Get-Content -LiteralPath $Path -Tail $Lines -ErrorAction SilentlyContinue | ForEach-Object { [string]$_ })
}
function Get-NotesPath {
  return (Join-Path (Join-Path $root "data") "notes.json")
}
function Get-TodosPath {
  return (Join-Path (Join-Path $root "data") "todos.json")
}
function Save-Notes {
  param($Notes)
  if ($null -eq $Notes) { $Notes = @() }
  if ($Notes -isnot [System.Array]) { $Notes = @($Notes) }
  $cleanNotes = @()
  foreach ($note in $Notes) {
    $name = [string]$note.name
    $url = [string]$note.url
    if ([string]::IsNullOrWhiteSpace($name) -or [string]::IsNullOrWhiteSpace($url)) { continue }
    $cleanNotes += [ordered]@{ name = $name.Trim(); url = $url.Trim() }
  }
  $dataDir = Split-Path -Parent (Get-NotesPath)
  if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Path $dataDir | Out-Null }
  $json = $cleanNotes | ConvertTo-Json -Depth 4 -Compress:$false
  if ($cleanNotes.Count -eq 1) { $json = "[$json]" }
  elseif ($cleanNotes.Count -eq 0) { $json = "[]" }
  [System.IO.File]::WriteAllText((Get-NotesPath), $json + "`r`n", [System.Text.UTF8Encoding]::new($false))
  return $cleanNotes.Count
}
function Save-Todos {
  param($Todos)
  if ($null -eq $Todos) { $Todos = @() }
  if ($Todos -isnot [System.Array]) { $Todos = @($Todos) }
  $cleanTodos = @()
  foreach ($todo in $Todos) {
    $text = [string]$todo.text
    if ([string]::IsNullOrWhiteSpace($text)) { continue }
    $cleanTodos += [ordered]@{ text = $text.Trim(); done = [bool]$todo.done }
  }
  $dataDir = Split-Path -Parent (Get-TodosPath)
  if (-not (Test-Path -LiteralPath $dataDir)) { New-Item -ItemType Directory -Path $dataDir | Out-Null }
  $json = $cleanTodos | ConvertTo-Json -Depth 4 -Compress:$false
  if ($cleanTodos.Count -eq 1) { $json = "[$json]" }
  elseif ($cleanTodos.Count -eq 0) { $json = "[]" }
  [System.IO.File]::WriteAllText((Get-TodosPath), $json + "`r`n", [System.Text.UTF8Encoding]::new($false))
  return $cleanTodos.Count
}
$listener.Start()
Write-Host "SIPP Sync server berjalan di http://localhost:$port/"
Write-Host "Tekan Ctrl+C untuk menghentikan server."
try {
  while ($true) {
    $client = $listener.AcceptTcpClient()
    try {
      $stream = $client.GetStream()
      $reader = [System.IO.StreamReader]::new($stream, $utf8, $false, 4096, $true)
      $request = Get-RequestInfo -Reader $reader
      if (-not $request) { Write-Text -Client $client -Text "Bad request." -StatusCode 400 -StatusText "Bad Request"; continue }
      $path = $request.Path
      if ($path -eq "/" -or $path -eq "/index.html") {
        Write-Text -Client $client -Text (Get-Content -LiteralPath (Join-Path $root "index.html") -Raw) -ContentType "text/html; charset=utf-8"
        continue
      }
      if ($path.StartsWith("/img/")) {
        $fileName = [System.IO.Path]::GetFileName($path)
        $filePath = Join-Path (Join-Path $root "img") $fileName
        if (-not (Test-Path -LiteralPath $filePath)) { Write-Text -Client $client -Text "File tidak ditemukan." -StatusCode 404 -StatusText "Not Found"; continue }
        Write-Response -Client $client -Body ([System.IO.File]::ReadAllBytes($filePath)) -ContentType "image/png"
        continue
      }
      if ($path -eq "/data/notes.json") {
        $notesPath = Get-NotesPath
        if (-not (Test-Path -LiteralPath $notesPath)) { Write-Text -Client $client -Text "[]" -ContentType "application/json; charset=utf-8"; continue }
        Write-Text -Client $client -Text (Get-Content -LiteralPath $notesPath -Raw) -ContentType "application/json; charset=utf-8"
        continue
      }
      if ($path -eq "/api/notes" -and $request.Method -eq "POST") {
        try {
          $payload = $request.Body; if ($request.Query.ContainsKey("payload")) { $payload = $request.Query["payload"] }; $notes = $payload | ConvertFrom-Json
          $count = Save-Notes -Notes $notes
          Write-Json -Client $client -Data @{ ok = $true; count = $count }
        } catch {
          Write-Json -Client $client -Data @{ ok = $false; error = $_.Exception.Message } -StatusCode 400 -StatusText "Bad Request"
        }
        continue
      }
      if ($path -eq "/data/todos.json") {
        $todosPath = Get-TodosPath
        if (-not (Test-Path -LiteralPath $todosPath)) { Write-Text -Client $client -Text "[]" -ContentType "application/json; charset=utf-8"; continue }
        Write-Text -Client $client -Text (Get-Content -LiteralPath $todosPath -Raw) -ContentType "application/json; charset=utf-8"
        continue
      }
      if ($path -eq "/api/todos" -and $request.Method -eq "POST") {
        try {
          $payload = $request.Body; if ($request.Query.ContainsKey("payload")) { $payload = $request.Query["payload"] }; $todos = $payload | ConvertFrom-Json
          $count = Save-Todos -Todos $todos
          Write-Json -Client $client -Data @{ ok = $true; count = $count }
        } catch {
          Write-Json -Client $client -Data @{ ok = $false; error = $_.Exception.Message } -StatusCode 400 -StatusText "Bad Request"
        }
        continue
      }      if ($path -eq "/api/run") {
        $target = Get-Target -Query $request.Query
        if (-not $target) { Write-Json -Client $client -Data @{ ok = $false; error = "Target tidak dikenal." } -StatusCode 400 -StatusText "Bad Request"; continue }
        $job = $jobs[$target]
        $batPath = Join-Path $job.Dir $job.Bat
        if (-not (Test-Path -LiteralPath $batPath)) { Write-Json -Client $client -Data @{ ok = $false; error = "File batch tidak ditemukan: $batPath" } -StatusCode 404 -StatusText "Not Found"; continue }
        if ($job.Process -and -not $job.Process.HasExited) { Write-Json -Client $client -Data @{ ok = $true; running = $true; message = "Sinkronisasi masih berjalan."; name = $job.Name }; continue }
        $logPath = Join-Path $job.Dir $job.Log
        if (Test-Path -LiteralPath $logPath) { Clear-Content -LiteralPath $logPath -ErrorAction SilentlyContinue }
        $process = Start-Process -FilePath "cmd.exe" -ArgumentList "/c", "`"$batPath`"" -WorkingDirectory $job.Dir -PassThru
        $jobs[$target].Process = $process
        Write-Json -Client $client -Data @{ ok = $true; running = $true; message = "Sinkronisasi dimulai."; name = $job.Name }
        continue
      }
      if ($path -eq "/api/log") {
        $target = Get-Target -Query $request.Query
        if (-not $target) { Write-Json -Client $client -Data @{ ok = $false; error = "Target tidak dikenal." } -StatusCode 400 -StatusText "Bad Request"; continue }
        $job = $jobs[$target]
        $running = $false
        if ($job.Process) { $running = -not $job.Process.HasExited }
        $logPath = Join-Path $job.Dir $job.Log
        Write-Json -Client $client -Data @{ ok = $true; running = $running; name = $job.Name; lines = @(Get-RecentLog -Path $logPath) }
        continue
      }
      if ($path.StartsWith("/sipp") -or $path.StartsWith("/mis") -or $path.StartsWith("/assets") -or $path.StartsWith("/favicon.ico")) {
        try {
          Add-Type -AssemblyName System.Net.Http
          $targetUrl = "http://192.168.0.1" + $request.RawUrl
          $handler = [System.Net.Http.HttpClientHandler]::new()
          $handler.AllowAutoRedirect = $false
          $handler.UseCookies = $false
          $proxyClient = [System.Net.Http.HttpClient]::new($handler)
          
          $reqMsg = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new($request.Method), $targetUrl)
          
          foreach ($key in $request.Headers.Keys) {
              if ($key -match "^(Host|Connection|Content-Length|Expect)$") { continue }
              $val = $request.Headers[$key]
              if ($key -eq "Referer") { $val = $val -replace "http://localhost:5300", "http://192.168.0.1" }
              try { $reqMsg.Headers.TryAddWithoutValidation($key, $val) | Out-Null } catch {}
          }
          
          if ($request.Body) {
              $reqMsg.Content = [System.Net.Http.StringContent]::new($request.Body, [System.Text.Encoding]::UTF8)
              if ($request.Headers.ContainsKey("Content-Type")) {
                  $reqMsg.Content.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse($request.Headers["Content-Type"])
              }
          }
          
          $resMsg = $proxyClient.SendAsync($reqMsg).GetAwaiter().GetResult()
          $statusCode = [int]$resMsg.StatusCode
          $statusDescription = $resMsg.ReasonPhrase
          
          $resHeaders = ""
          foreach ($header in $resMsg.Headers) {
              $key = $header.Key
              if ($key -eq "Location") { 
                  $val = ($header.Value -join ", ") -replace "http://192.168.0.1", "http://localhost:5300"
                  $resHeaders += "Location: $val`r`n"
                  continue
              }
              if ($key -eq "Set-Cookie") {
                  foreach ($c in $header.Value) {
                      $safeC = $c -replace "(?i)SameSite=[^;]+;?", "" -replace "(?i)Secure;?", ""
                      $resHeaders += "Set-Cookie: $safeC`r`n"
                  }
                  continue
              }
              if ($key -match "^(Transfer-Encoding|Connection)$") { continue }
              $val = $header.Value -join ", "
              $resHeaders += "$($key): $val`r`n"
          }
          if ($resMsg.Content) {
              foreach ($header in $resMsg.Content.Headers) {
                  $key = $header.Key
                  if ($key -match "^(Content-Length)$") { continue }
                  $val = $header.Value -join ", "
                  $resHeaders += "$($key): $val`r`n"
              }
          }
          
          $resBytes = @()
          if ($resMsg.Content) {
              $resBytes = $resMsg.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
              if ($resMsg.Content.Headers.ContentType -and ($resMsg.Content.Headers.ContentType.MediaType -match "text/html|application/javascript")) {
                  $content = $utf8.GetString($resBytes)
                  $content = $content -replace "http://192.168.0.1", "http://localhost:5300"
                  $resBytes = $utf8.GetBytes($content)
              }
          }
          
          $header = "HTTP/1.1 $statusCode $statusDescription`r`n" + $resHeaders + "Content-Length: $($resBytes.Length)`r`nConnection: close`r`n`r`n"
          $headerBytes = $utf8.GetBytes($header)
          
          $stream.Write($headerBytes, 0, $headerBytes.Length)
          if ($resBytes.Length -gt 0) { $stream.Write($resBytes, 0, $resBytes.Length) }
          
          $reqMsg.Dispose()
          $resMsg.Dispose()
          $proxyClient.Dispose()
        } catch {
          Write-Text -Client $client -Text "Proxy Exception: $($_.Exception.Message)" -StatusCode 502 -StatusText "Bad Gateway"
        }
        continue
      }
      Write-Text -Client $client -Text "Not found." -StatusCode 404 -StatusText "Not Found"
    } catch {
      try { Write-Json -Client $client -Data @{ ok = $false; error = $_.Exception.Message } -StatusCode 500 -StatusText "Internal Server Error" } catch {}
    } finally {
      $client.Close()
    }
  }
} finally {
  $listener.Stop()
}
