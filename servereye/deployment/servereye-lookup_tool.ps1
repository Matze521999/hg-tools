#Requires -Version 5.1

$ErrorActionPreference = "Stop"

# ================================================
# Konfiguration
# ================================================

if ($PSScriptRoot) {
    $ScriptDirectory = $PSScriptRoot
}
else {
    $ScriptDirectory = (Get-Location).Path
}

$ApiKeyFile = Join-Path $ScriptDirectory "apikey.txt"
$AuthParams = @{}
$InteractiveLogin = $false
$AuthMode = ""

# ================================================
# Modul laden
# ================================================

if (-not (Get-Module -ListAvailable -Name ServerEye.Powershell.Helper)) {

    Write-Host "Installiere ServerEye PowerShell Helper..." -ForegroundColor Yellow

    Install-Module `
        -Name ServerEye.Powershell.Helper `
        -Scope CurrentUser `
        -Force
}

Import-Module ServerEye.Powershell.Helper

# ================================================
# Authentifizierung
# ================================================

if (Test-Path -LiteralPath $ApiKeyFile -PathType Leaf) {

    $ApiKey = (Get-Content -LiteralPath $ApiKeyFile -Raw).Trim()

    if ([string]::IsNullOrWhiteSpace($ApiKey)) {
        throw "Die Datei apikey.txt ist leer."
    }

    $AuthParams = @{
        AuthToken = $ApiKey
    }

    $AuthMode = "API-Key"

    Write-Host "API-Key aus Datei geladen." -ForegroundColor Green

}
else {

    Write-Host "Keine apikey.txt gefunden." -ForegroundColor Yellow
    Write-Host "Interaktive Anmeldung erforderlich."

    Connect-SESession -Persist | Out-Null

    $InteractiveLogin = $true
    $AuthMode = "Interaktiver Login"
}

# ================================================
# Kundensuche
# ================================================

function Search-Customer {

    $Search = Read-Host "Kundenname (Teilstring, leer = alle)"

    Get-SECustomer -All @AuthParams |
        Where-Object { $_.Name -like "*$Search*" } |
        Sort-Object Name
}

# ================================================
# Template-Suche
# ================================================

function Search-Template {

    $Search = Read-Host "Templatename (Teilstring, leer = alle)"

    Get-SETemplate @AuthParams |
        Where-Object { $_.Name -like "*$Search*" } |
        Sort-Object Name
}

# ================================================
# Tag-Suche
# ================================================

function Search-Tag {

    $Search = Read-Host "Tagname (Teilstring, leer = alle)"

    Get-SETag @AuthParams |
        Where-Object { $_.Name -like "*$Search*" } |
        Sort-Object Name
}

# ================================================
# Nummerierte Einzelauswahl
# ================================================

function Select-ListItem {

    param(
        [object[]]$Items,
        [string]$Title,
        [string]$DisplayProperty = "Name"
    )

    if (-not $Items -or $Items.Count -eq 0) {

        Write-Host "Keine Eintraege gefunden." -ForegroundColor Red
        return
    }

    Write-Host ""
    Write-Host $Title -ForegroundColor Cyan
    Write-Host "------------------------------------------------"

    for ($i = 0; $i -lt $Items.Count; $i++) {

        $DisplayName = $Items[$i].$DisplayProperty

        Write-Host "[$($i + 1)] $DisplayName"
    }

    Write-Host "[0] Abbrechen"
    Write-Host ""

    do {

        $InputValue = Read-Host "Auswahl"
        $Number = 0

        $Valid = [int]::TryParse(
            $InputValue,
            [ref]$Number
        )

        if ($Valid -and $Number -eq 0) {
            return
        }

        if ($Valid -and
            $Number -ge 1 -and
            $Number -le $Items.Count) {

            return $Items[$Number - 1]
        }

        Write-Host "Ungueltige Auswahl." -ForegroundColor Red

    } while ($true)
}

# ================================================
# Nummerierte Tag-Mehrfachauswahl
# ================================================

function Select-Tags {

    param(
        [object[]]$Items
    )

    if (-not $Items -or $Items.Count -eq 0) {

        Write-Host "Keine Tags gefunden." -ForegroundColor Yellow
        return
    }

    Write-Host ""
    Write-Host "Tags auswaehlen" -ForegroundColor Cyan
    Write-Host "------------------------------------------------"

    for ($i = 0; $i -lt $Items.Count; $i++) {

        Write-Host "[$($i + 1)] $($Items[$i].Name)"
    }

    Write-Host "[0] Keine Tags"
    Write-Host ""
    Write-Host "Mehrfachauswahl moeglich, z.B. 1,3,5"

    do {

        $InputValue = Read-Host "Auswahl"

        if ($InputValue -eq "0" -or
            [string]::IsNullOrWhiteSpace($InputValue)) {

            return
        }

        $SelectedTags = @()
        $ValidSelection = $true

        foreach ($Entry in ($InputValue -split ",")) {

            $Number = 0

            $Valid = [int]::TryParse(
                $Entry.Trim(),
                [ref]$Number
            )

            if (-not $Valid -or
                $Number -lt 1 -or
                $Number -gt $Items.Count) {

                $ValidSelection = $false
                break
            }

            $SelectedTags += $Items[$Number - 1]
        }

        if ($ValidSelection) {

            return ($SelectedTags |
                Sort-Object TagID -Unique)
        }

        Write-Host "Ungueltige Auswahl." -ForegroundColor Red

    } while ($true)
}

# ================================================
# Deployment-Assistent
# ================================================

function New-DeploymentCommand {

    Write-Host ""
    Write-Host "================================================" -ForegroundColor Cyan
    Write-Host "          ServerEye Deployment-Assistent"
    Write-Host "================================================" -ForegroundColor Cyan

    # --------------------------------------------
    # Schritt 1: Kunde
    # --------------------------------------------

    Write-Host ""
    Write-Host "[1/4] Kunde auswaehlen" -ForegroundColor Yellow

    $Customers = @(Search-Customer)

    $Customer = Select-ListItem `
        -Items $Customers `
        -Title "Gefundene Kunden"

    if (-not $Customer) {
        return
    }

    Write-Host "Kunde: $($Customer.Name)" -ForegroundColor Green

    # --------------------------------------------
    # Schritt 2: OCC-Connector
    # --------------------------------------------

    Write-Host ""
    Write-Host "[2/4] OCC-Connector auswaehlen" -ForegroundColor Yellow

    $Connectors = @(
        Get-SEOCCConnector `
            -CustomerId $Customer.CustomerID `
            @AuthParams |
        Sort-Object Name |
        Select-Object Name, MachineName, ConnectorID,
            @{
                Name = "DisplayName"
                Expression = {
                    "$($_.Name) [$($_.MachineName)]"
                }
            }
    )

    $Connector = Select-ListItem `
        -Items $Connectors `
        -Title "Verfuegbare OCC-Connectoren" `
        -DisplayProperty "DisplayName"

    if (-not $Connector) {
        return
    }

    Write-Host "Connector: $($Connector.Name)" -ForegroundColor Green

    # --------------------------------------------
    # Schritt 3: Template
    # --------------------------------------------

    Write-Host ""
    Write-Host "[3/4] Template auswaehlen" -ForegroundColor Yellow

    $Templates = @(
        Get-SETemplate @AuthParams |
            Sort-Object Name
    )

    $Template = Select-ListItem `
        -Items $Templates `
        -Title "Verfuegbare Templates ($($Templates.Count))"

    if (-not $Template) {
        return
    }

    Write-Host "Template: $($Template.Name)" -ForegroundColor Green
    Write-Host "TemplateID: $($Template.TemplateID)" -ForegroundColor DarkGray

    # --------------------------------------------
    # Schritt 4: Tags
    # --------------------------------------------

    Write-Host ""
    Write-Host "[4/4] Tags auswaehlen" -ForegroundColor Yellow

    $Tags = @(
        Get-SETag @AuthParams |
            Sort-Object Name
    )

    $SelectedTags = @(Select-Tags -Items $Tags)

    $TagIDs = (
        $SelectedTags |
            Select-Object -ExpandProperty TagID
    ) -join ","

    $TagNames = (
        $SelectedTags |
            Select-Object -ExpandProperty Name
    ) -join ", "

    Write-Host ""
    Write-Host "Ausgewaehlte Tags: $TagNames" -ForegroundColor Green
    Write-Host "TagIDs: $TagIDs" -ForegroundColor DarkGray

    # --------------------------------------------
    # IDs pruefen
    # --------------------------------------------

    if (-not $Customer.CustomerID -or
        -not $Connector.ConnectorID -or
        -not $Template.TemplateID) {

        throw "Mindestens eine erforderliche ID fehlt."
    }

    # --------------------------------------------
    # Zusammenfassung
    # --------------------------------------------

    Write-Host ""
    Write-Host "================================================" -ForegroundColor Cyan
    Write-Host "          Deployment-Zusammenfassung"
    Write-Host "================================================" -ForegroundColor Cyan

    Write-Host "Kunde:       $($Customer.Name)"
    Write-Host "CustomerID:  $($Customer.CustomerID)"
    Write-Host ""
    Write-Host "Connector:   $($Connector.Name)"
    Write-Host "ParentGuid:  $($Connector.ConnectorID)"
    Write-Host ""
    Write-Host "Template:    $($Template.Name)"
    Write-Host "TemplateID:  $($Template.TemplateID)"
    Write-Host ""
    Write-Host "Tags:        $TagNames"
    Write-Host "TagIDs:      $TagIDs"

    # --------------------------------------------
    # Deployment-Befehl generieren
    # --------------------------------------------

    $Lines = @(
        '.\Deploy-ServerEye.ps1'
        '     -Deploy Sensorhub'
        "     -CustomerID '$($Customer.CustomerID)'"
        "     -ParentGuid '$($Connector.ConnectorID)'"
        '     -ApiKey $apiKey'
        "     -TemplateID '$($Template.TemplateID)'"
    )

    if ($TagIDs) {
        $Lines += "     -TagIDs '$TagIDs'"
    }

    # Backtick und Zeilenumbruch zwischen Parametern

    $Command = $Lines -join (' `' + "`r`n")

    # --------------------------------------------
    # Ausgabe
    # --------------------------------------------

    Write-Host ""
    Write-Host "================================================" -ForegroundColor Green
    Write-Host "          Fertiger Deployment-Befehl"
    Write-Host "================================================" -ForegroundColor Green
    Write-Host ""

    Write-Host $Command -ForegroundColor White

    # --------------------------------------------
    # Zwischenablage
    # --------------------------------------------

    try {

        Set-Clipboard -Value $Command

        Write-Host ""
        Write-Host "Befehl wurde in die Zwischenablage kopiert!" `
            -ForegroundColor Green

    }
    catch {

        Write-Host "Zwischenablage nicht verfuegbar." `
            -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host 'Hinweis: $apiKey muss in der Zielkonsole gesetzt sein.' `
        -ForegroundColor Yellow
}

# ================================================
# Hauptmenue
# ================================================

try {

    do {

        Clear-Host

        Write-Host "================================================" -ForegroundColor Cyan
        Write-Host "           ServerEye Lookup Tool v2.0"
        Write-Host "================================================" -ForegroundColor Cyan

        Write-Host ""
        Write-Host "Authentifizierung: $AuthMode" -ForegroundColor Green
        Write-Host ""

        Write-Host "[1] CustomerID ermitteln"
        Write-Host "[2] ParentGuid / OCC-Connector ermitteln"
        Write-Host "[3] TemplateID ermitteln"
        Write-Host "[4] TagID ermitteln"
        Write-Host "[5] Kundenuebersicht"
        Write-Host "[6] Sensorhubs eines Kunden anzeigen"
        Write-Host ""
        Write-Host "[7] Deployment-Befehl generieren" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "[0] Beenden"
        Write-Host ""

        $Selection = Read-Host "Auswahl"

        Write-Host ""

        try {

            switch ($Selection) {

                "1" {

                    Search-Customer |
                        Format-Table Name,
                            CustomerID,
                            CustomerNumber -AutoSize
                }

                "2" {

                    Search-Customer |
                        Get-SEOCCConnector @AuthParams |
                        Format-Table Customer,
                            Name,
                            MachineName,
                            @{
                                Name = "ParentGuid"
                                Expression = { $_.ConnectorID }
                            } -AutoSize
                }

                "3" {

                    Search-Template |
                        Format-Table Name,
                            TemplateID -AutoSize
                }

                "4" {

                    Search-Tag |
                        Format-Table Name,
                            TagID -AutoSize
                }

                "5" {

                    $Customers = @(Search-Customer)

                    foreach ($Customer in $Customers) {

                        Write-Host "========================================" `
                            -ForegroundColor Cyan

                        Write-Host "Kunde:        $($Customer.Name)"
                        Write-Host "CustomerID:   $($Customer.CustomerID)"
                        Write-Host "Kundennummer: $($Customer.CustomerNumber)"
                        Write-Host ""

                        Write-Host "OCC-Connectoren:" -ForegroundColor Yellow

                        Get-SEOCCConnector `
                            -CustomerId $Customer.CustomerID `
                            @AuthParams |
                            Format-Table Name,
                                MachineName,
                                @{
                                    Name = "ParentGuid"
                                    Expression = { $_.ConnectorID }
                                } -AutoSize
                    }
                }

                "6" {

                    Search-Customer |
                        Get-SESensorhub @AuthParams |
                        Sort-Object Name |
                        Format-Table Customer,
                            Name,
                            SensorhubID,
                            OSName,
                            OSVersion -AutoSize
                }

                "7" {

                    New-DeploymentCommand
                }

                "0" {

                    Write-Host "Sitzung wird beendet."
                }

                default {

                    Write-Host "Ungueltige Auswahl." -ForegroundColor Red
                }
            }
        }
        catch {

            Write-Host ""
            Write-Host "Fehler: $($_.Exception.Message)" -ForegroundColor Red
        }

        if ($Selection -ne "0") {

            Write-Host ""
            Read-Host "Enter druecken, um zum Menue zurueckzukehren" |
                Out-Null
        }

    } while ($Selection -ne "0")
}
finally {

    if ($InteractiveLogin) {

        Disconnect-SESession
    }
}
