# MCP Studio

<img src=".github/app-icon.png" alt="App-Icon von MCP Studio" width="128">

[English](README.md)

MCP Studio ist eine native macOS-App zum Untersuchen und Ausprobieren von MCP-Servern. Sie zeigt Tools, Ressourcen, Ressourcenvorlagen und Prompts, sendet gezielte Requests und stellt Ergebnisse als aufklappbares Schema oder JSON dar. Außerdem zeichnet sie MCP-Kommunikation anderer Clients auf. Ein LLM ist dafür nicht erforderlich.

![Screenshot von MCP Studio](.github/screenshot.jpg)

## Bauen und starten

Voraussetzungen sind macOS 14 oder neuer und die Xcode Command Line Tools mit Swift 6. Im Projektordner:

```sh
./scripts/build-app.sh
open "dist/MCP Studio.app"
```

Der Build erzeugt standardmäßig eine lokal ad hoc signierte App für die Architektur des Build-Rechners. Das App-Bundle enthält auch den lokalen Demo-Server. Tests laufen mit `swift test`.

Bei Ad-hoc-Signaturen kann macOS nach einem Update erneut eine Freigabe für den Schlüsselbund verlangen. Wenn du ein Code-Signing-Zertifikat besitzt, setze die Umgebungsvariable `MCP_STUDIO_SIGNING_IDENTITY` beim Bauen auf den Namen oder SHA-1-Fingerabdruck der Signieridentität. Verwende für Folgeversionen dieselbe Identität. Beim Wechsel der Signatur können vorhandene Einträge eine neue Freigabe erfordern.

Der Workflow **Build macOS app** läuft bei Pushes auf `main`, für Pull Requests und auf manuellen Start. Nach einem erfolgreichen Lauf steht in GitHub unter **Actions** das ZIP-Artefakt **MCP-Studio-macOS-arm64.zip** mit der Apple-Silicon-App bereit.

## Verwenden

1. Öffne das **Stadtarchiv** für eine Demo oder füge mit **+** einen eigenen Server hinzu.
2. Trage für **Streamable HTTP** die vollständige MCP-Endpunkt-URL ein. Optional kannst du einen Bearer-Token und HTTP-Header setzen. HTTP und HTTPS funktionieren auch mit entfernten Endpunkten, etwa über einen Tailscale-Hostnamen oder eine Tailscale-IP. Gib den MCP-Pfad und bei Bedarf den Port an, zum Beispiel `http://vps.example-tailnet.ts.net:8080/mcp`. Bei HTTP schützt die App die Verbindung nicht zusätzlich mit TLS.
3. Wähle für **Lokaler Prozess** die ausführbare Datei. Trage jedes Argument in eine eigene Zeile ein. Die App startet das Programm ohne Shell mit den eingegebenen Argumenten, dem optionalen Arbeitsverzeichnis und den ergänzten Umgebungsvariablen.
4. Wähle einen Katalogeintrag. Bei Tools kannst du zwischen Formular und JSON-Editor wechseln. Informationen zu möglichen Auswirkungen stammen aus der Tool-Beschreibung des Servers. Der Ausführen-Button sendet den Aufruf unabhängig von dieser Einstufung.
5. Wechsle im Ergebnis zwischen **Schema** und **JSON**. In der Schemaansicht öffnet **Bild vergrößern** eine größere Vorschau. Mit **Bild speichern …** speicherst du das Bild im Originalformat. Das Menü am Ergebnis bietet Kopieren, JSON-Export und für flache Datensätze CSV. Der Sitzungsverlauf bleibt bis zum Beenden der App verfügbar.

Die App wählt Deutsch oder Englisch anhand der bevorzugten Systemsprachen. Sind beide nicht aufgeführt, startet sie auf Englisch. Unter **MCP Studio → Einstellungen → Sprache** kannst du Deutsch, Englisch oder die Systemsprache auswählen. Über das Kontextmenü des Stadtarchivs lässt sich der Demo-Server ausblenden. Unter **Einstellungen → Demo-Server anzeigen** kannst du ihn wiederherstellen.

Serverprofile liegen in den lokalen App-Einstellungen. Bearer-Token, Headerwerte und Werte von Umgebungsvariablen liegen im macOS-Schlüsselbund. Zugangsdaten für lokale Server gehören in Umgebungsvariablen, da Argumente als Teil des Profils gespeichert werden.

Beim Verbinden und beim Start einer HTTP-Aufzeichnung liest MCP Studio die Zugangsdaten ohne Passwortdialog. Fehlt die Freigabe, gib die Serverdaten ein und wähle **Einmal verwenden**. Die Eingabe gilt nur für diese Verbindung oder Aufzeichnung. Der gespeicherte Eintrag bleibt unverändert. Über **Schlüsselbund verwenden …** kannst du stattdessen die gespeicherten Daten abrufen. Dabei sowie beim Bearbeiten oder Entfernen eines Profils kann macOS nach dem Schlüsselbundpasswort fragen.

## MCP-Kommunikation aufzeichnen

Wähle einen lokalen Server und öffne **MCP-Aufzeichnung → Neue Aufzeichnung**. Kopiere die angezeigten Codex-TOML- oder JSON-Felder in die bestehende Serverkonfiguration des Clients und ersetze dort `command` und `args`. Umgebungsvariablen und Arbeitsverzeichnis bleiben im Client konfiguriert. Verbinde den Client anschließend neu; MCP Studio zeigt die zusammengesetzten Nachrichten während der Sitzung an. Zum Beenden trennst du den Client. Jeder Client-Start benötigt eine neue Aufzeichnung, da vorhandene Dateien nicht überschrieben werden. Aufzeichnungsdateien lassen sich in der Ansicht erneut öffnen oder in den Papierkorb legen.

Bei einem Streamable-HTTP-Profil startet **Neue Aufzeichnung** einen lokalen Proxy. Ersetze die Server-URL im Client durch die angezeigte lokale URL und verbinde ihn neu. Der Proxy leitet Anfragen an den eingestellten HTTP- oder HTTPS-Endpunkt weiter, überträgt SSE-Antworten fortlaufend und erhält MCP-Sitzungs-Header. Client-Header haben Vorrang; im Profil gespeicherte Header und Bearer-Token ergänzen fehlende Header. Beende den Proxy anschließend in der App. Die lokale URL enthält einen Zugangsschlüssel: Wer sie kennt und lokal auf den Rechner zugreifen kann, kann den Proxy und dessen hinterlegte Zugangsdaten verwenden.

Die HTTP-Aufzeichnung erfasst JSON- und SSE-Nachrichten über Streamable HTTP; der ältere separate HTTP+SSE-Transport und Browser-OAuth werden nicht unterstützt. Anfragen mit `Origin`-Header werden abgewiesen, und Weiterleitungen werden nicht verfolgt. Anfragekörper und aufgezeichnete JSON-Antworten sind auf jeweils 32 MB begrenzt. HTTP-Header und die Fehlerausgabe des Servers werden nicht angezeigt oder aufgezeichnet. HTTP-Fehler, ungültige oder nicht aus JSON bestehende Antworten und unterbrochene Streams erscheinen möglicherweise nicht als MCP-Nachricht. HTTPS verwendet die reguläre Zertifikatsprüfung des Systems. Ein Client auf einem anderen Gerät kann den lokalen Proxy nicht erreichen.

Die Datei liegt im temporären Ordner des Benutzers, ist nur für ihn lesbar und kann von macOS entfernt werden. Sie enthält ungeschwärzte Nachrichten und möglicherweise vertrauliche Daten. Die Ansicht hält höchstens 2.000 Nachrichten im Speicher; die Datei bleibt vollständig, sofern kein Aufzeichnungsfehler auftritt. Das Vorhandensein der Datei zeigt nicht an, ob der Client noch verbunden ist.

Die App enthält auch einen Vermittler für lokale stdio-Server. Konfiguriere den MCP-Client so, dass er statt des Serverprogramms die ausführbare Datei `Contents/MacOS/MCPRecorder` aus dem App-Bundle startet. Die Argumente sind `--log`, der absolute Pfad zu einer **neuen** Aufzeichnungsdatei, `--`, der absolute Pfad zum Serverprogramm und dessen übliche Argumente. Der Server übernimmt die Umgebung und das Arbeitsverzeichnis des Clients. Beispiel:

```text
MCPRecorder --log /pfad/zur/neuen-aufzeichnung.jsonl -- /absoluter/pfad/zum/server server-argument
```

Der Client muss über den Vermittler neu verbunden werden; eine bestehende Sitzung lässt sich nicht übernehmen. Jeder Start benötigt einen anderen, noch nicht vorhandenen Dateipfad. Die Datei wird nur für den eigenen Benutzer les- und schreibbar angelegt und enthält JSON-Zeilen mit Zeitstempel, Richtung und Base64-kodierten Datenblöcken. Ein Block entspricht nicht unbedingt einer vollständigen MCP-Nachricht; zur Auswertung müssen die dekodierten Blöcke je Richtung in Reihenfolge zusammengesetzt werden. Die Fehlerausgabe des Servers wird an den Client weitergereicht und nicht aufgezeichnet. Schreibfehler meldet der Vermittler über stderr; die Aufzeichnung ist dann unvollständig. Die Mitschnitte enthalten ungeschwärzte Daten und möglicherweise vertrauliche Informationen; lösche sie, wenn sie nicht mehr benötigt werden.

Der Vermittler lässt sich nach einem Debug-Build mit `python3 Tests/test_recorder.py` testen.

## MCP-Kompatibilität

Unterstützt werden `2026-07-28`, `2025-11-25`, `2025-06-18` und `2025-03-26` über Streamable HTTP oder stdio. Die App verarbeitet JSON- und SSE-Antworten über Streamable HTTP. OAuth im Browser, separates HTTP+SSE von 2024 und interaktive MCP-Erweiterungen wie MCP Apps liegen außerhalb des Funktionsumfangs. Falls ein Server zusätzliche Client-Fähigkeiten für eine Operation voraussetzt, zeigt die App die entsprechende Antwort an.

## Aufbau

`MCPCore` enthält den MCP-Client und die Transportschichten. `MCPStudio` enthält die SwiftUI-Oberfläche und die Profilverwaltung. `MCPDemo` ist ein lokaler stdio-Server mit fiktiven Ausstellungsdaten. `MCPRecorder` leitet stdio-Kommunikation weiter und zeichnet sie auf.
