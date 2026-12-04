# 9. Architekturentscheidungen

> Teil der [Architektur nach arc42](README.md). Stand: 2026-12-04.

| Nr. | Entscheidung | Warum |
| --- | --- | --- |
| 1 | Kern als eigenes Repo, Apps binden ihn als Submodul ein | Ein Stand für alle Apps, jede App hebt ihn bewusst an; Klonen ohne Token, weil öffentlich. |
| 2 | Geschichte mit `git filter-repo` übernommen | `git log --follow` zeigt, warum der Code so ist, auch vor dem Umzug. |
| 3 | Konfiguration über `Kern.setup` statt Hooks je Modul | Ein Ort, prüfbar (unbekannte Schlüssel sind Fehler), Vorgaben stabil. |
| 4 | Der Kern zeichnet nichts | Jede App hat ihre eigene Darstellung; der Kern liefert nur Daten. |
| 5 | Opus im C-Teil, Abläufe in Lua | Rechenzeit im Callback nur in C machbar; Abläufe bleiben testbar. |
| 6 | Tests der App bleiben in der App, Tests des Kerns hier | Jede Seite prüft das, was sie ändert; die Attrappe ist klein genug für eine Kopie. |
| 7 | Beispiel-App statt nur Bibliotheksbau | `pdc` braucht eine App; so prüft die CI auch das Einbinden über den Link. |
