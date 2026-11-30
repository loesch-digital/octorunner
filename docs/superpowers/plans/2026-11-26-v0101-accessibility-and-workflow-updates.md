# OctoRunner 0.10.1 — Abschluss der Accessibility- und Workflow-Prüfung

## Ausgangslage

OctoRunner 0.10.0 stürzte auf macOS 27.2 bei Accessibility-Abfragen in geöffneten Workflow-Details ab. Die Absturzberichte zeigten eine rekursive Auflösung von Accessibility-Beschriftungen in SwiftUI und AppKit. Bei der lokalen Beobachtung übernahm die gespeicherte Workflow-Historie die Jobwechsel automatisch. Die sichtbaren Zähler und Karten wurden anschließend mit isolierten Testdaten geprüft.

## Umsetzung und Abnahme

- [x] Der macOS-UI-Test reproduzierte vor der Korrektur auf Deutsch und Englisch, dass der Jobname die Beschriftungen des Log-Buttons und des GitHub-Links überlagerte.
- [x] Die Korrektur beschränkt die Accessibility-Beschriftung auf den aufklappbaren Kopf. Der UI-Test prüft die Aktionen und Schritte beim Öffnen über die Runner-Karte und die Workflow-Historie sowie das Ein- und Ausklappen. Das Live-Log wurde separat mit einer lokalen Logdatei geprüft.
- [x] Ohne manuellen Refresh wechselte die Anzeige für laufende und wartende Workflows von `1 / 1` über `1 / 0` auf `0 / 0`. Beim Übergang zeigte die Runner-Karte den letzten fehlgeschlagenen Job und den neu laufenden PR-Job. Nach dessen Abschluss zeigte der Tageszähler zwei abgeschlossene Workflows und der Seitenleisten-Badge verschwand.
- [x] Ein Swift-Test prüft zusätzlich den Wechsel zwischen Jobs desselben Workflows und stellt sicher, dass eine verspätete Antwort keine neuere Jobzuordnung überschreibt.

Die neun UI-Tests liefen mit einem isolierten Runner in der macOS-CI. Die lokale Systemanmeldung blockierte den Start von XCTest auf dem Mac, auf dem der Absturz gemeldet worden war.

## Freigabe

- [x] [PR #56](https://github.com/loesch-digital/octorunner/pull/56) wurde nach grüner CI gemergt. Auf `main` bestanden [548 Swift-Tests, 45 Skripttests und 9 macOS-UI-Tests](https://github.com/loesch-digital/octorunner/actions/runs/45846448709).
- [x] [OctoRunner 0.10.1](https://github.com/loesch-digital/octorunner/releases/tag/v0.10.1) wurde als signiertes und von Apple notarisiertes Apple-Silicon-Archiv veröffentlicht. Die SHA-256-Prüfsumme des Archivs stimmt mit dem Homebrew-Cask überein.
