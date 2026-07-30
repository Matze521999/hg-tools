Import-Module Veeam.Backup.PowerShell -DisableNameChecking

$CsvPath = 'C:\Temp\Backup-History.csv'
$CsvDirectory = Split-Path -Path $CsvPath -Parent

if (-not (Test-Path -LiteralPath $CsvDirectory)) {
    New-Item -Path $CsvDirectory -ItemType Directory -Force | Out-Null
}

$AllSessions = Get-VBRBackupSession

$Export = foreach ($Session in ($AllSessions | Sort-Object CreationTime -Descending)) {
    $JobType = [string]$Session.JobType

    $IsBackup = $JobType -eq 'Backup'
    $IsBackupCopy = (
        $JobType -eq 'BackupSync' -or
        $JobType -match 'BackupCopy'
    )

    if (-not ($IsBackup -or $IsBackupCopy)) {
        continue
    }

    $Category = if ($IsBackupCopy) { 'Backup Copy' } else { 'Backup' }

    $Start = [datetime]$Session.CreationTime
    $EndText = ''
    $DurationText = ''

    if ($null -ne $Session.EndTime) {
        try {
            $End = [datetime]$Session.EndTime

            if ($End.Year -gt 1900 -and $End -ge $Start) {
                $Duration = $End - $Start
                $EndText = $End.ToString('dd.MM.yyyy HH:mm:ss')
                $DurationText = '{0}:{1:00}:{2:00}' -f `
                    [math]::Floor($Duration.TotalHours),
                    $Duration.Minutes,
                    $Duration.Seconds
            }
        }
        catch {
            $EndText = ''
            $DurationText = ''
        }
    }

    $JobName = [string]$Session.Name

    if (
        $Session.PSObject.Properties['JobName'] -and
        -not [string]::IsNullOrWhiteSpace([string]$Session.JobName)
    ) {
        $JobName = [string]$Session.JobName
    }

    [PSCustomObject][ordered]@{
        'Kategorie'           = $Category
        'Job'                 = $JobName
        'Startdatum und Zeit' = $Start.ToString('dd.MM.yyyy HH:mm:ss')
        'Enddatum und Zeit'   = $EndText
        'Dauer'               = $DurationText
        'Ergebnis'            = [string]$Session.Result
        'Status'              = [string]$Session.State
        'Veeam-Jobtyp'        = $JobType
    }
}

$ExportCount = @($Export).Count

if ($ExportCount -gt 0) {
    $Export | Export-Csv `
        -Path $CsvPath `
        -Delimiter ';' `
        -NoTypeInformation `
        -Encoding UTF8

    Write-Host ''
    Write-Host "Export abgeschlossen: $CsvPath"
    Write-Host "Exportierte Eintraege: $ExportCount"
}
else {
    Write-Warning 'Keine passenden Backup- oder Backup-Copy-Sessions gefunden.'
}

Write-Host ''
Write-Host 'Gefundene Veeam-Jobtypen:'
$AllSessions |
    Group-Object JobType |
    Sort-Object Name |
    Select-Object Name, Count |
    Format-Table -AutoSize
