# Native Textkorrektur

Dieser Entwicklungszweig portiert den Codex-only-Referenzstand 1.5.4 nach C++20.
Das Produkt besteht aus einer Win32-EXE. Ihr Modus `--composer-worker <PID>` führt
UI Automation isoliert auf einem MTA-Thread aus. Der offizielle Codex App Server
bleibt ein eigener Kindprozess und verwendet die vorhandene Codex-Anmeldung.
Ab 2.2.0 kann die Korrektur in Textfeldern beliebiger Apps arbeiten, auch in
Browsern. Erkannt werden beschreibbare Text- und Dokumentfelder mit
Tastaturfokus. Passwort-, Such-, Code-, Token-, Pfad- und andere technische
Felder bleiben ausgeschlossen. Apps sind Opt-in: Ab Werk sind
nur Codex und LearnHarness aktiv. Weitere Apps schaltest du unter „Aktiv in“ im
Tray-Menü ein; die Auswahl steht als `enabledApps` in `settings.json`. Mit
„Codex-Korrekturen vorbereiten“ sendet die App den Entwurf in allen aktiven Apps
nach einer Tipppause vorab an Codex; eingesetzt wird das Ergebnis erst nach dem
Tastenkürzel.

Ein kleiner Stift am Textzeiger zeigt, dass die Korrektur für das fokussierte
Feld bereit ist. Ausgelöst wird sie über das eingestellte Tastenkürzel. Solange
sie läuft, dreht sich an der Stelle des Stifts ein Ladesymbol. Ist sie fertig,
steht dort ein grüner Haken, bis du den Text änderst oder erneut korrigierst.
Codex und LearnHarness werden wie jede andere App behandelt. Ein lokaler
LearnHarness-Fork, der über `electron.exe` läuft, erscheint im Menü als eigene
App.

## Claude Haiku als Backup

Scheitert eine Korrektur über Codex, versucht die App sie einmal mit Claude Haiku
(`claude-haiku-5-5`). Sie ruft dazu die installierte Claude-Code-CLI
(`%USERPROFILE%\.local\bin\claude.exe` oder `claude.exe` im `PATH`) im
Headless-Modus auf. Es gilt die dort angemeldete claude.ai-Anmeldung; ein
API-Schlüssel ist nicht nötig. Verwendet wird die schnellste Konfiguration:
Effort `low`, keine Werkzeuge, MCP-Server, Einstellungsdateien oder
Slash-Befehle, keine gespeicherte Sitzung und nur der Korrektur-Prompt.
Prompt, Schutzbereiche und Prüfung des Ergebnisses sind dieselben wie bei Codex.
Vorabkorrekturen laufen nur über Codex. Ohne Claude Code bleibt alles wie
bisher; scheitert auch Haiku, zeigt die App den Codex-Fehler an.

Meldet Codex ein verbrauchtes Kontingent (`usageLimitExceeded`), schaltet die
App in den Kontingent-Modus: Korrekturen gehen direkt an Haiku, Vorabkorrekturen
ruhen, und ein Claude-Prozess wartet bereits gestartet auf die nächste Anfrage.
Das spart den Start der CLI (rund 1 s) und belegt dafür etwa 115 MB RAM. Höchstens
alle fünf Minuten fragt die App bei einer Korrektur im Hintergrund
`account/rateLimits/read` ab; meldet Codex `ordinaryUsageAllowed`, korrigiert
wieder Codex und der wartende Prozess wird beendet. In den
Einstellungen nennt „Letzter Status“ den Anbieter, der korrigiert hat.

Live-Prüfung: `CLF_RUN_LIVE=1` und `CLF_LIVE_BACKEND=claude` setzen und
`native/build/Release/live_backend_probe.exe` starten.

## Vergleichsreferenz

Die C#-Quellen unter `src/` und deren Tests bleiben als Vergleichsreferenz erhalten.
Sie gehören nicht zum nativen Produktpaket. Auch die Programme unter `tests/`
werden nicht installiert.

## Bauen und prüfen

Voraussetzungen sind Visual Studio Build Tools 2022 mit MSVC v143, Windows SDK
einschließlich Windows ICU und CMake. `nlohmann/json` 3.12.0 liegt mit seiner
MIT-Lizenz im Repository. CMake prüft den SHA-256 des offiziellen Einzelheaders.
Es werden keine Abhängigkeiten während des Builds nachgeladen.

```powershell
.\scripts\build-native.ps1
```

Der Aufruf baut und prüft die nativen Ziele. Das erzeugte Paket unter
`dist/native-win-x64` enthält ausschließlich die EXE und Lizenzhinweise.
Ein erfolgreich gebautes Paket ersetzt keine Ressourcen- oder Live-Abnahme.

Für die Aktualisierung einer vorhandenen nativen Installation verwende in
PowerShell 7 `./scripts/build-native.ps1 -Install`. Ein vorhandenes, geprüftes
Paket lässt sich mit `./scripts/install-native.ps1` einspielen. Der Installer prüft die
Begleitdateien und sichert nur die EXE, die er austauscht. Nach dem Neustart
liegt die vorherige EXE unter
`%LOCALAPPDATA%\Programs\CodexLanguageFix\rollback\CodexLanguageFix.exe`.
Bei identischer Prüfsumme ist kein Austausch erforderlich.

Der differenzielle Vergleich verwendet das unveränderte Verhalten der C#-Referenz:

```powershell
dotnet build native/tests/reference/NativeReference.csproj -c Release
python native/tests/run_differential.py `
  --native native/build/Release/native_differential.exe `
  --reference native/tests/reference/bin/Release/net8.0-windows/win-x64/CodexLanguageFix.Tests.exe `
  --report benchmark-results/native-differential.json
python native/tests/test_worker_protocol.py `
  --exe native/build/Release/CodexLanguageFix.exe `
  --report benchmark-results/native-worker-protocol.json
```

Der Kernvergleich deckt Schutzbereiche, Platzhalterwiederherstellung, Textstruktur,
Layoutwiederherstellung, Edit- und Rückwärtspläne, Wiederholungen, Cache-Schlüssel
und UTF-16-Graphemgrenzen ab. Der Prozess-Protokolltest erfasst keine echten Editoren.
Für UI- und Vordergrundtests werden ausschließlich künstliche Entwürfe verwendet.

## Schreiben und Speicher

Vor dem Schreiben werden Prozess, Fenster, Runtime-ID, Fokus, Ausgangstext und
Auswahl erneut geprüft. Änderungen werden rückgelesen. Ein unklarer Teilschreibzustand
wird nicht automatisch wiederholt.

Historische Tokens und Layoutcaches enthalten reine Daten. Layoutprüfungen lesen
Identität und Geometrie frisch. Ein dokumentweiter Fallback wird als vollständige
Suche gezählt und erhält keinen vermeintlich lokalen Geometriecache. Diagnose-APIs
liefern numerische Zähler ohne Texte, Kontodaten oder Tokens. Diagnoseinstrumente
müssen vor der abschließenden RAM-Abnahme abgekoppelt werden.

Die Graphemsegmentierung entspricht den Regeln der .NET-8-Referenz und fragt
Unicode-Eigenschaften über die Windows-ICU-C-API ab. Texte werden nicht normalisiert.
Quelle und Lizenz stehen in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
