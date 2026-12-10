param([Parameter(Mandatory=$true)][string]$Output)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$desktop = [System.Windows.Automation.AutomationElement]::RootElement
$children = [System.Windows.Automation.TreeScope]::Children
$descendants = [System.Windows.Automation.TreeScope]::Descendants
$all = [System.Windows.Automation.Condition]::TrueCondition
$title = 'Export verification evidence'
$root = Split-Path -Parent $PSScriptRoot
$Output = [System.IO.Path]::GetFullPath($Output)
New-Item -ItemType Directory -Force -Path $Output | Out-Null
$target = Join-Path $Output 'native-evidence.json'
$report = Join-Path $Output 'dialog-report.json'
$log = Join-Path $Output 'native-dialog.log'
$errLog = Join-Path $Output 'native-dialog-stderr.log'
if ((Test-Path -LiteralPath $target) -or (Test-Path -LiteralPath $report)) {
    throw 'qualification requires a fresh evidence directory'
}
$racket = (Get-Command racket -ErrorAction Stop).Source
$harness = Join-Path $root 'scripts/glaze-dialog-smoke.rkt'
$proc = Start-Process -FilePath $racket -ArgumentList ('"{0}" "{1}"' -f $harness,$Output) -WorkingDirectory $root -RedirectStandardOutput $log -RedirectStandardError $errLog -PassThru
$dialog = $null
function Wait-For([string]$description,[scriptblock]$probe) {
    $deadline = [DateTime]::UtcNow.AddSeconds(40)
    while ([DateTime]::UtcNow -lt $deadline) {
        try { $observed = & $probe; if ($observed) { return $observed } }
        catch [System.Windows.Automation.ElementNotAvailableException] {}
        Start-Sleep -Milliseconds 150
    }
    throw "timed out: $description"
}
function Phase([string]$name) {
    [void](Wait-For "phase $name" {
        (Test-Path -LiteralPath $log) -and
            (@(Get-Content -LiteralPath $log) -ccontains "dialog-case: $name")
    })
}
function Find-Dialog {
    # Only a visible window from our isolated Racket child, never an
    # unrelated desktop dialog or an injected return value.
    $matches = @($desktop.FindAll($children,$all) | Where-Object {
        $_.Current.ProcessId -eq $proc.Id -and $_.Current.Name -ceq $title -and
        -not $_.Current.IsOffscreen
    })
    if ($matches.Count -eq 1) { return $matches[0] }
}
function Find-Control($window,$type,[string[]]$ids,[string[]]$names) {
    $matches = @($window.FindAll($descendants,$all) | Where-Object {
        $_.Current.ControlType -eq $type -and $_.Current.IsEnabled -and
        -not $_.Current.IsOffscreen -and
        (($ids -contains $_.Current.AutomationId) -or ($names -contains $_.Current.Name))
    })
    if ($matches.Count -eq 1) { return $matches[0] }
}
function Invoke-Button($window,[string]$id,[string]$name) {
    $button = Wait-For "$name button" {
        Find-Control $window ([System.Windows.Automation.ControlType]::Button) @($id) @($name)
    }
    $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
}
try {
    Phase 'cancel'
    $dialog = Wait-For 'native cancel window' { Find-Dialog }
    Invoke-Button $dialog '2' 'Cancel'
    Phase 'save'
    if (Test-Path -LiteralPath $target) { throw 'cancellation created evidence' }
    # Reacquire the native window; Win32 can reuse window handles.
    $dialog = Wait-For 'native save window' { Find-Dialog }
    $field = Wait-For 'native file name field' {
        Find-Control $dialog ([System.Windows.Automation.ControlType]::Edit) @('1152','1001') @('File name:','File name')
    }
    $field.SetFocus()
    $value = $field.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
    $value.SetValue($target)
    [void](Wait-For 'exact requested file name' { $value.Current.Value -ceq $target })
    Invoke-Button $dialog '1' 'Save'
    Phase 'complete'
    if (-not $proc.WaitForExit(10000)) { throw 'dialog harness did not exit' }
    if ($proc.ExitCode -ne 0) { throw "dialog harness failed: $($proc.ExitCode)" }
    if (-not (Test-Path -LiteralPath $report -PathType Leaf)) { throw 'missing dialog report' }
    $evidence = Get-Content -LiteralPath $report -Raw | ConvertFrom-Json
    if ($evidence.platform -cne 'windows' -or $evidence.scope -cne 'native-dialog-adapter-integration' -or
        $evidence.hardware -cne 'none' -or $evidence.cancel.status -cne 'cancelled' -or
        $evidence.save.status -cne 'saved' -or $evidence.exactSnapshot -ne $true -or
        -not (Test-Path -LiteralPath $target -PathType Leaf)) { throw 'invalid native dialog evidence' }
    Write-Host 'Native Windows cancel/save and exact snapshot qualified'
} finally {
    if ($dialog -and -not $proc.HasExited) {
        try {
            @($dialog.FindAll($descendants,$all) | Select-Object -First 300 | ForEach-Object {
                @{name=$_.Current.Name;id=$_.Current.AutomationId;role=$_.Current.ControlType.ProgrammaticName}
            }) | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $Output 'failure-accessibility.json') -Encoding utf8NoBOM
        } catch { Write-Warning "Unable to capture dialog tree: $_" }
    }
    if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
    foreach ($path in @($log,$errLog)) {
        if (Test-Path -LiteralPath $path) { Get-Content -LiteralPath $path | Write-Host }
    }
}
