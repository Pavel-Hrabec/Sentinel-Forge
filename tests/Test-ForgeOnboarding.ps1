Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$launcher = Join-Path $root 'Start-SentinelForge.ps1'
$configPath = [System.IO.Path]::GetTempFileName()
$global:ForgeOnboardingAnswers = [System.Collections.Generic.Queue[string]]::new()
$global:ForgeOnboardingCalls = [System.Collections.Generic.List[object]]::new()
$tenant = '00000000-0000-0000-0000-000000000001'
$subscription = '00000000-0000-0000-0000-000000000002'
$workspace = '00000000-0000-0000-0000-000000000003'

function global:Read-Host {
    param([string]$Prompt)
    if ($global:ForgeOnboardingAnswers.Count -eq 0) { throw "Unexpected onboarding prompt: $Prompt" }
    return $global:ForgeOnboardingAnswers.Dequeue()
}
function global:az {
    $global:ForgeOnboardingCalls.Add(@($args))
    $global:LASTEXITCODE = 0
    $command = $args -join ' '
    switch -Wildcard ($command) {
        'bicep version*' { 'Bicep CLI version (test)' }
        'login *' {
            if ($env:AZURE_CORE_LOGIN_EXPERIENCE_V2 -ne 'off') { throw 'Sign-in would prompt for another subscription selection.' }
        }
        'account set *' { }
        'extension list*' { '[]' }
        'monitor log-analytics workspace list*' {
            @([ordered]@{
                id = '/subscriptions/00000000-0000-0000-0000-000000000002/resourceGroups/student-lab/providers/Microsoft.OperationalInsights/workspaces/student-sentinel'
                customerId = '00000000-0000-0000-0000-000000000003'
                name = 'student-sentinel'; location = 'westeurope'
            }) | ConvertTo-Json -AsArray
        }
        'account show*' { '{"tenantId":"00000000-0000-0000-0000-000000000001"}' }
        default { throw "Unexpected Azure command during onboarding: $command" }
    }
}

try {
    foreach ($answer in @('invalid-guid', $tenant, $subscription, $workspace, 'yes', '0')) {
        $global:ForgeOnboardingAnswers.Enqueue($answer)
    }
    $result = (& $launcher -ConfigPath $configPath 6>&1 | Out-String)
    $settings = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
    if ($settings.tenantId -ne $tenant -or $settings.subscriptionId -ne $subscription -or $settings.workspaceId -ne $workspace) {
        throw 'Sequential onboarding did not save the selected IDs.'
    }
    if ($settings.workspaceName -ne 'student-sentinel' -or $result -notmatch 'Sentinel workspace: student-sentinel') {
        throw 'The target Sentinel workspace was not resolved and displayed.'
    }
    $login = @($global:ForgeOnboardingCalls | Where-Object { $_[0] -eq 'login' })
    if ($login.Count -ne 1 -or $login[0] -notcontains $tenant -or $login[0] -contains '--use-device-code') {
        throw 'Onboarding must use normal Azure CLI interactive sign-in for the selected tenant without forcing device-code authentication.'
    }
    $global:ForgeOnboardingCalls.Clear()
    $global:ForgeOnboardingAnswers.Enqueue('0')
    $returning = (& $launcher -ConfigPath $configPath 6>&1 | Out-String)
    if ($returning -notmatch 'Sentinel workspace: student-sentinel' -or
        @($global:ForgeOnboardingCalls | Where-Object { $_[0] -eq 'login' }).Count) {
        throw 'Returning students should see the saved target without another onboarding sign-in.'
    }
    $global:ForgeOnboardingCalls.Clear()
    foreach ($answer in @('', '', '', 'no')) { $global:ForgeOnboardingAnswers.Enqueue($answer) }
    $cached = (& $launcher -Action Configure -ConfigPath $configPath 6>&1 | Out-String)
    if ($cached -notmatch 'Sentinel workspace: student-sentinel' -or
        @($global:ForgeOnboardingCalls | Where-Object { $_[0] -eq 'login' }).Count) {
        throw 'Students reusing a cached sign-in must still resolve and see the selected workspace.'
    }
    $module = Get-Module SentinelForge
    $dependencies = (& $module {
        function Get-Command { param($Name, $ErrorAction) return $null }
        Show-ForgeDependencies -PreviewOnly
    } 6>&1 | Out-String)
    if ($dependencies -notmatch 'Missing Azure CLI' -or $dependencies -notmatch 'Python 3.10') {
        throw 'Missing dependencies were not explained.'
    }
    if ($global:ForgeOnboardingAnswers.Count) { throw 'Unused onboarding answers remain.' }
    Write-Output 'First-run, ID validation, saved configuration, tenant sign-in, dependency messages and returning-user display passed with mocked Azure calls.'
} finally {
    Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
    Remove-Item Function:\global:Read-Host -ErrorAction SilentlyContinue
    Remove-Item Function:\global:az -ErrorAction SilentlyContinue
    Remove-Variable ForgeOnboardingAnswers, ForgeOnboardingCalls -Scope Global -ErrorAction SilentlyContinue
}
