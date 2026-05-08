# Classes must be dot-sourced before public functions so [ZabbixSession] is resolvable.
# Connect-ZXInstance lives in Classes/ZabbixSession.ps1 (same compilation unit as the
# class) to satisfy the PS 5.1 requirement that [TypeName]::new() is only resolvable
# within the compilation unit where the class was defined.
$Classes = @(Get-ChildItem -Path "$PSScriptRoot\Classes\*.ps1" -ErrorAction SilentlyContinue)
$Public  = @(Get-ChildItem -Path "$PSScriptRoot\Public\*.ps1"  -ErrorAction SilentlyContinue)

foreach ($file in @($Classes + $Public)) {
    try {
        . $file.FullName
    } catch {
        Write-Error "Failed to import $($file.FullName): $_"
    }
}

Export-ModuleMember -Function 'Connect-ZXInstance', 'ConvertFrom-UnixTimeStamp', 'ConvertTo-UnixTimeStamp'
Export-ModuleMember -Alias *
