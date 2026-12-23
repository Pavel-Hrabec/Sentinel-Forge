$ErrorActionPreference = 'Stop'
$expectedName = '__FORGE_MACHINE__'
$runId = '__FORGE_RUN__'
$null = [guid]::Parse($runId)
if ($env:COMPUTERNAME -ine $expectedName -or $expectedName -notmatch '^sf[0-9a-f]{8}$') {
    throw 'This activity only runs on its newly provisioned Forge VM.'
}
$suffix = $runId.Replace('-','').Substring(0,8)
$account = "test$suffix"
$service = "test-service-$suffix"
$task = "test-task-$suffix"
$baseDirectory = [IO.Path]::GetFullPath((Join-Path $env:ProgramData 'SentinelForge'))
$directory = [IO.Path]::GetFullPath((Join-Path $baseDirectory $runId))
if (-not $directory.StartsWith($baseDirectory+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'The test directory is outside the expected SentinelForge directory.'
}
if ((Test-Path -LiteralPath $directory) -or (Get-LocalUser -Name $account -ErrorAction SilentlyContinue) -or
    (Get-Service -Name $service -ErrorAction SilentlyContinue) -or
    (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue)) {
    throw 'A test object already exists. Review the earlier activity before running again.'
}
$null = New-Item -ItemType Directory -Path $directory -Force
try {
    whoami.exe
    hostname.exe
    Get-CimInstance Win32_OperatingSystem | Select-Object Caption, Version
    $bytes = New-Object byte[] 24
    $random = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $random.GetBytes($bytes) } finally { $random.Dispose() }
    $randomPassword = 'Aa1!' + [Convert]::ToBase64String($bytes)
    $null = New-LocalUser -Name $account -Password (ConvertTo-SecureString $randomPassword -AsPlainText -Force) -Description "Temporary test account $runId"
    $administrators = Get-LocalGroup -SID 'S-1-5-32-544'
    Add-LocalGroupMember -Group $administrators -Member $account
    $null = New-Service -Name $service -BinaryPathName "$env:SystemRoot\System32\cmd.exe /c exit 0" -StartupType Manual
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\cmd.exe" -Argument "/c echo test > $directory\task.txt"
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddHours(1)
    $null = Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -User SYSTEM -RunLevel Highest
    Start-ScheduledTask -TaskName $task
    Start-Sleep -Seconds 3
    Write-Output 'Completed local discovery, account/group changes, service registration and scheduled-task activity.'
} finally {
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
    & sc.exe delete $service | Out-Null
    Remove-LocalUser -Name $account -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $directory) { Remove-Item -LiteralPath $directory -Recurse -Force }
}
