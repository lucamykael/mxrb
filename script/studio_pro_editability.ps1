[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$BatchDirectory,
    [Parameter(Mandatory=$true)][string]$ToolRoot,
    [Parameter(Mandatory=$true)][string]$JavaHome
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$stub = $null
$failed = $false
try {
    # A separate local HTTP server proves that the edited REST consumer sends its body.
    $stub = Start-Job {
        $listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add('http://127.0.0.1:9395/')
        $listener.Start()
        try {
            while ($listener.IsListening) {
                $request = $listener.GetContextAsync()
                while (-not $request.IsCompleted) { Start-Sleep -Milliseconds 100 }
                $context = $request.GetAwaiter().GetResult()
                $reader = New-Object System.IO.StreamReader($context.Request.InputStream)
                try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
                $context.Response.StatusCode = if ($context.Request.Url.AbsolutePath -eq '/echo') { 200 } else { 400 }
                $context.Response.ContentType = 'text/plain; charset=utf-8'
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
                $context.Response.ContentLength64 = $bytes.Length
                $context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                $context.Response.Close()
            }
        } finally { $listener.Close() }
    }
    $ready = $false
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        try {
            $probe = Invoke-WebRequest 'http://127.0.0.1:9395/echo' -Method Post -Body 'ready' -UseBasicParsing -TimeoutSec 2
            if ($probe.Content -eq 'ready') { $ready = $true; break }
        } catch { Start-Sleep -Milliseconds 500 }
    }
    if (-not $ready) { throw 'Local HTTP fixture did not start' }
    foreach ($scenario in @('business-edits', 'marketplace-edits')) {
        $selector = if ($scenario -eq 'business-edits') { '.mx-name-RunClient' } else { '.mx-name-Stacked_ColumnChart' }
        foreach ($variant in @('source', 'roundtrip')) {
            $label = "$scenario-$variant"
            Write-Output "Running native acceptance: $label"
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'studio_pro_runtime.ps1') `
                -Package "$BatchDirectory/results/$label/$label.mda" `
                -ToolRoot $ToolRoot -JavaHome $JavaHome `
                -EvidenceDirectory "$BatchDirectory/results/runtime-$label" `
                -ScenarioPath "$BatchDirectory/scenarios/$scenario.js" -PageReadySelector $selector
            Write-Output "Native acceptance finished: $label (exit $LASTEXITCODE)"
            if ($LASTEXITCODE -ne 0) { $failed = $true }
        }
    }
    if ($failed) { throw 'Edited business or Marketplace acceptance failed; inspect runtime reports' }
} finally {
    if ($null -ne $stub) {
        Stop-Job $stub
        Remove-Job $stub -Force
    }
}
