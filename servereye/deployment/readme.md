# ServerEye Lookup Tool

Interaktives PowerShell-Skript zur Abfrage von ServerEye-Informationen und zur Generierung von Deployment-Befehlen.

## Voraussetzungen

- PowerShell 5.1 oder neuer
- Modul `ServerEye.Powershell.Helper` (wird bei Bedarf installiert)
- ServerEye-Zugang oder API-Key

## Verwendung

Optional eine Datei `apikey.txt` mit dem API-Key im Skriptverzeichnis ablegen. Ohne diese Datei erfolgt eine interaktive Anmeldung.

```powershell
.\Get-ServerEyeInfo.ps1
```

## Funktionen

- CustomerID anhand des Kundennamens ermitteln
- ParentGuid der OCC-Connectoren ermitteln
- TemplateIDs und TagIDs anzeigen
- Kunden- und Sensorhub-Übersicht anzeigen
- Deployment-Befehl über Menüpunkt 7 generieren und in die Zwischenablage kopieren

Templates und Tags werden im Deployment-Assistenten als Auswahllisten angezeigt. Mehrere Tags können durch Kommas getrennt ausgewählt werden.

## Deployment

Vor Ausführung des generierten Befehls muss `$apiKey` in der Zielkonsole gesetzt sein:

```powershell
$apiKey = (Get-Content .\apikey.txt -Raw).Trim()
```

Das Lookup-Tool führt selbst kein Deployment aus. Die API-Key-Datei ist vor unbefugtem Zugriff zu schützen und darf nicht ins Repository eingecheckt werden.
