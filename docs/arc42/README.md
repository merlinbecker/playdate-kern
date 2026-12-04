# Architektur des Playdate-Kerns nach arc42

> Ein Dokument je Kapitel, kurz und für Architekten: Konzepte und das Warum. Schnittstelle im Detail: [README des Repos](../../README.md).

**In fünf Minuten:** [Kapitel 1](01-einfuehrung-und-ziele.md) für Zweck und Ziele, [Kapitel 5](05-bausteinsicht.md) für die Module, [Kapitel 6](06-laufzeitsicht.md) für den Weg einer Aufnahme.

| Kapitel | Inhalt |
| --- | --- |
| 1 | [Einführung und Ziele](01-einfuehrung-und-ziele.md) |
| 2 | [Randbedingungen](02-randbedingungen.md) |
| 3 | [Kontextabgrenzung](03-kontextabgrenzung.md) |
| 4 | [Lösungsstrategie](04-loesungsstrategie.md) |
| 5 | [Bausteinsicht](05-bausteinsicht.md) |
| 6 | [Laufzeitsicht](06-laufzeitsicht.md) |
| 7 | [Verteilungssicht](07-verteilungssicht.md) |
| 8 | [Querschnittliche Konzepte](08-querschnittliche-konzepte.md) |
| 9 | [Architekturentscheidungen](09-architekturentscheidungen.md) |
| 10 | [Qualitätsszenarien](10-qualitaetsszenarien.md) |
| 11 | [Risiken und technische Schulden](11-risiken.md) |
| 12 | [Glossar](12-glossar.md) |

## Pflege

Jede Spec nennt die betroffenen Kapitel, jede Umsetzung zieht sie im selben Commit nach (Verfassung, Prinzip V). Diagramme nur als PlantUML-Blöcke mit der lokalen C4-Kopie; die CI (`docs.yml`) rendert und prüft sie.
