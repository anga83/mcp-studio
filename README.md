# MCP Studio

MCP Studio ist eine native macOS-App zum Untersuchen und Ausprobieren von MCP-Servern. Sie zeigt Tools, Ressourcen, Ressourcenvorlagen und Prompts, sendet gezielte Requests und stellt Ergebnisse als aufklappbares Schema oder JSON dar. Ein LLM ist dafür nicht erforderlich.

## Bauen und starten

Voraussetzungen sind macOS 14 oder neuer und die Xcode Command Line Tools mit Swift 6. Im Projektordner:

```sh
./scripts/build-app.sh
open "dist/MCP Studio.app"
```

Der Build erzeugt eine lokal ad-hoc signierte App für die Architektur des Build-Rechners. Das App-Bundle enthält auch den lokalen Demo-Server. Tests laufen mit `swift test`.

## Verwenden

1. Öffne das **Stadtarchiv** für eine Demo oder füge mit **+** einen eigenen Server hinzu.
2. Trage für **Streamable HTTP** die vollständige MCP-Endpunkt-URL ein. Optional kannst du einen Bearer-Token und HTTP-Header setzen. HTTPS ist für entfernte Rechner erforderlich. Lokale Loopback-Adressen dürfen HTTP verwenden.
3. Wähle für **Lokaler Prozess** die ausführbare Datei. Trage jedes Argument in eine eigene Zeile ein. Die App startet das Programm ohne Shell mit den eingegebenen Argumenten, dem optionalen Arbeitsverzeichnis und den ergänzten Umgebungsvariablen.
4. Wähle einen Katalogeintrag. Bei Tools kannst du zwischen Formular und JSON-Editor wechseln. Informationen zu möglichen Auswirkungen stammen aus der Tool-Beschreibung des Servers. Der Ausführen-Button sendet den Aufruf unabhängig von dieser Einstufung.
5. Wechsle im Ergebnis zwischen **Schema** und **JSON**. Das Menü am Ergebnis bietet Kopieren, JSON-Export und für flache Datensätze CSV. Der Sitzungsverlauf bleibt bis zum Beenden der App verfügbar.

Serverprofile liegen in den lokalen App-Einstellungen. Bearer-Token, Headerwerte und Werte von Umgebungsvariablen liegen im macOS-Schlüsselbund. Zugangsdaten für lokale Server gehören in Umgebungsvariablen, da Argumente als Teil des Profils gespeichert werden.

## MCP-Kompatibilität

Unterstützt werden `2026-07-28`, `2025-11-25`, `2025-06-18` und `2025-03-26` über Streamable HTTP oder stdio. Die App verarbeitet JSON- und SSE-Antworten über Streamable HTTP. OAuth im Browser, separates HTTP+SSE von 2024 und interaktive MCP-Erweiterungen wie MCP Apps liegen außerhalb des Funktionsumfangs. Falls ein Server zusätzliche Client-Fähigkeiten für eine Operation voraussetzt, zeigt die App die entsprechende Antwort an.

## Aufbau

`MCPCore` enthält den MCP-Client und die Transportschichten. `MCPStudio` enthält die SwiftUI-Oberfläche und die Profilverwaltung. `MCPDemo` ist ein lokaler stdio-Server mit fiktiven Ausstellungsdaten.
