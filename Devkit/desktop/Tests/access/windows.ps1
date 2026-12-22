param([Parameter(Mandatory)][string]$App)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$element = [System.Windows.Automation.AutomationElement]
$types = [System.Windows.Automation.ControlType]

function Wait-For([scriptblock]$Find, [string]$What) {
    for ($try = 0; $try -lt 100; $try++) {
        if ($process.HasExited) { throw "LoomDesktop exited with $($process.ExitCode)" }
        try { $found = & $Find } catch [System.Windows.Automation.ElementNotAvailableException] { $found = $null }
        if ($found) { return $found }
        Start-Sleep -Milliseconds 100
    }
    throw "timed out: $What"
}

function Get-Node { $window.FindAll('Descendants', [System.Windows.Automation.Condition]::TrueCondition) }

function Find-Node($Type, [string]$Name) {
    Get-Node | Where-Object { $_.Current.ControlType -eq $Type -and $_.Current.Name -eq $Name } | Select-Object -First 1
}

function Get-Pattern($Type, [string]$Name, $Pattern) {
    (Wait-For { Find-Node $Type $Name } "$($Type.ProgrammaticName) $Name").GetCurrentPattern($Pattern::Pattern)
}

function Get-State { Get-Node | ForEach-Object { $_.Current.Name } | Where-Object { $_ -like 'state *' } | Select-Object -First 1 }

function Assert-State([string]$Text) { $null = Wait-For { (Get-State) -ceq $Text } "'$Text', last '$(Get-State)'" }

$process = Start-Process "$App\LoomDesktop.exe" -ArgumentList "`"$PSScriptRoot\access.loom`" --size 420x560" -PassThru
try {
    $owned = New-Object System.Windows.Automation.PropertyCondition($element::ProcessIdProperty, $process.Id)
    $window = Wait-For { $element::RootElement.FindFirst('Children', $owned) } 'the window'
    $null = Wait-For { Get-State } 'the screen'
    foreach ($node in Get-Node) { "$($node.Current.ControlType.ProgrammaticName) '$($node.Current.Name)' $($node.Current.BoundingRectangle)" }
    if (Get-Node | Where-Object { $_.Current.Name -like '*Nothing here*' }) { throw 'a view with the role none is exposed' }
    $line = (Wait-For { Find-Node $types::Text 'Read the rules' } 'the rules text').Current.BoundingRectangle
    $rules = (Wait-For { Find-Node $types::Hyperlink 'rules' } 'the rules link').Current.BoundingRectangle
    if ($rules.Width -le 0 -or $rules.Left -le $line.Left -or [Math]::Abs($rules.Right - $line.Right) -gt 1) {
        throw "expected the link at the right edge of the text, got $rules in $line"
    }
    Assert-State 'state false 40 0 0 none'
    (Get-Pattern $types::Button 'Save' ([System.Windows.Automation.InvokePattern])).Invoke()
    Assert-State 'state false 40 1 0 none'
    (Get-Pattern $types::RadioButton 'Night' ([System.Windows.Automation.SelectionItemPattern])).Select()
    Assert-State 'state false 40 1 1 none'
    (Get-Pattern $types::Hyperlink 'rules' ([System.Windows.Automation.InvokePattern])).Invoke()
    Assert-State 'state false 40 1 1 https://example.com/rules'
    (Get-Pattern $types::Button 'Alerts' ([System.Windows.Automation.TogglePattern])).Toggle()
    Assert-State 'state true 40 1 1 https://example.com/rules'
    (Get-Pattern $types::Slider 'Volume' ([System.Windows.Automation.RangeValuePattern])).SetValue(70)
    Assert-State 'state true 70 1 1 https://example.com/rules'
    (Find-Node $types::Edit 'Name').SetFocus()
    $null = Wait-For { (Find-Node $types::Edit 'Name').Current.HasKeyboardFocus } 'the focused field'
    'passed'
} finally {
    if (-not $process.HasExited) { $process.Kill() }
}
