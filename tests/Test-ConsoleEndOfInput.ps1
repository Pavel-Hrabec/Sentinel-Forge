Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$configPath = [IO.Path]::GetTempFileName()
try {
    @{
        tenantId = '00000000-0000-0000-0000-000000000001'
        subscriptionId = '00000000-0000-0000-0000-000000000002'
        workspaceId = '00000000-0000-0000-0000-000000000003'
        workspaceName = 'offline-sentinel'
    } | ConvertTo-Json | Set-Content -LiteralPath $configPath
    foreach ($inputText in @('', "1$([Environment]::NewLine)", "2$([Environment]::NewLine)", "3$([Environment]::NewLine)", "5$([Environment]::NewLine)")) {
        $start = [Diagnostics.ProcessStartInfo]::new((Get-Command pwsh).Source)
        $start.UseShellExecute = $false
        $start.RedirectStandardInput = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        foreach ($argument in @('-NoProfile', '-File', (Join-Path $root 'Start-SentinelForge.ps1'), '-ConfigPath', $configPath, '-PreviewOnly')) {
            $start.ArgumentList.Add($argument)
        }
        $process = [Diagnostics.Process]::Start($start)
        try {
            $output = $process.StandardOutput.ReadToEndAsync()
            $errors = $process.StandardError.ReadToEndAsync()
            $process.StandardInput.Write($inputText)
            $process.StandardInput.Close()
            if (-not $process.WaitForExit(15000)) {
                $process.Kill($true)
                throw 'The console menu did not exit after its input stream closed.'
            }
            if ($process.ExitCode -ne 0) { throw $errors.GetAwaiter().GetResult() }
            if ($output.GetAwaiter().GetResult().Length -gt 20000) { throw 'The menu repeated after end of input.' }
        } finally { $process.Dispose() }
    }
    Write-Output 'Main, scenario, detection, telemetry utility and infrastructure menus exit cleanly when console input closes.'
} finally {
    Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
}
