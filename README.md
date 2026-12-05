# Playdate-Kern

Gemeinsamer Kern für Playdate-Apps, die mit einem Server über die Geräte-API von Pocket Concierge sprechen: Sprachaufnahme mit Opus im C-Teil (Rückfall PCM), Sendepuffer mit Speicher bis zur Bestätigung, gehaltene TLS-Verbindung mit Vorwärmen, Upload über die TCP-API mit echtem Fortschritt, Netztest (Lua und C) und Kopplung per Gerätecode. Der Kern zeichnet nichts selbst: Darstellung, Karten und Bedienung gehören der App.

Entstanden in [Pocket Concierge](https://github.com/merlinbecker/pocket-concierge) (dort Spec 053); die Geschichte der Dateien ist hier erhalten. Spec-Nummern in Kommentaren des Codes beziehen sich auf Pocket Concierge: 037 Kopplung, 047 Upload am Stück, 048 Netz und Netztest, 049 Opus im C-Teil, 053 Kern. Specs dieses Repos liegen unter `specs/`, die Architektur unter `docs/arc42/`.

## Inhalt

| Pfad | Aufgabe |
| --- | --- |
| `lua/kern.lua` | `Kern.setup{…}`, `Kern.config`, Vorgaben, `Kern.version()` |
| `lua/settings.lua` | `Config`, Adresse und Geräteschlüssel im Datastore, Entwickler-Overlay `config.pdz` |
| `lua/net.lua` | eine HTTP-Anfrage gleichzeitig, Keep-alive, Lesezeit 30 s, Halten, Vorwärmen, WLAN wecken |
| `lua/nettcp.lua` | HTTP/1.1 über die TCP-API mit echtem Fortschritt |
| `lua/outbox.lua` | Sendepuffer: Aufnahmen (`rec/<id>.raw`) und Interaktionen, Backoff, Wiederaufnahme, Diagnose |
| `lua/recorder.lua` | Aufnahme: Opus über `opusrec`, sonst PCM mit Herunterrechnen und Normalisierung, Töne, Rettung nach Absturz |
| `lua/opus.lua` | Opus nutzbar?, Absturzmarke, Berichte an `diagPath`, C-Netztest |
| `lua/netztest.lua` | Netztest (WLAN, HTTP, TCP, C), Ergebnis als Textzeilen für ein Fenster der App |
| `lua/pairing.lua` | Adresseingabe und Gerätecode-Kopplung; liefert den Bildschirm als Textblöcke |
| `c/opusrec_pd.c`, `c/opusrec_pd.h` | Lua-Tabelle `opusrec`, Mikrofon-Callback, Datei, C-Netztest, `eventHandler` |
| `c/opusrec_core.*`, `c/fir_taps.h`, `c/opusrec_alloc.h` | Ring, Tiefpass, 16 kHz, AGC, Opus SILK, Format PDOP (plattformunabhängig) |
| `c/Makefile`, `c/opus.mk` | Gerätebau mit `common.mk` des SDK, Quellen und Optionen von libopus |
| `c/test/` | Linux-Prüfstand (gcc, espeak-ng): Dauer, Qualität, Rechenzeit, Speicher, AGC; `opusdec.py` dekodiert PDOP |
| `example/` | kleinste App mit dem Kern (Kopplung, B nimmt auf, Netztest); baut in der CI das `.pdx` |
| `tests/` | Lua-Tests mit lupa und einer Attrappe der Playdate-API (`umgebung.py`) |

## Schnittstelle

### Konfiguration

Die App lädt `kern.lua` zuerst und ruft einmal `Kern.setup{…}`. Die Module lesen `Kern.config` erst beim Aufruf. Unbekannte Schlüssel sind ein Fehler. `Kern.reset()` stellt die Vorgaben wieder her.

| Schlüssel | Vorgabe | Wirkung |
| --- | --- | --- |
| `appName` | `"Playdate-App"` | Name in Texten der Kopplung |
| `netReason` | `"Mit dem Server verbinden"` | Grund bei der Netzwerk-Erlaubnis |
| `micReason` | `"Sprache aufnehmen"` | Grund bei der Mikrofon-Erlaubnis |
| `userAgent` | `"Playdate-Kern"` | User-Agent beim Upload über TCP |
| `pairTitle` | `appName .. " koppeln"` | Titel der Kopplung |
| `pairAddressHint` | neutraler Text mit `appName` | Hinweis bei der Adresseingabe |
| `pairKeyboardHint` | Beispiel `host:port` | Hinweis unter der Tastatur |
| `pairConfirmHint` | `"Code auf dem Server bestätigen"` | Hinweis über dem Code |
| `pairUnavailableHint` | Text zu 503 | Fehlertext, wenn der Dienst fehlt |
| `version` | `version+buildNumber` aus `pdxinfo` | Text oder Funktion; ändert sie sich, versucht der C-Encoder nach einem Absturz wieder |
| `settingsStore`, `outboxStore`, `opusStore` | `"settings"`, `"outbox"`, `"opusrec"` | Dateien im Datastore |
| `recPath` | `"/rec"` | `GET {recPath}/{id}`, `PUT …/chunk/{n}`, `POST …/done` |
| `probePath` | `"/rec/probe"` | Vorwärmen (`?n=0`) und Netztest |
| `diagPath` | `"/rec/diag"` | Diagnose (Fehler, Absturz, Netztest) |
| `interactionPath` | `"/interaction"` | Interaktionen aus dem Puffer |
| `pairPath`, `pairPollPath` | `"/geraet/v1/kopplung"`, `…/abholen` | Kopplung |
| `pairArt`, `pairName` | `"playdate"`, `"Playdate"` | Art und Name des Geräts bei der Kopplung |
| `drawScreen(spec)` | – | zeichnet den Bildschirm der Kopplung (`{title, cols, blocks}`, Block `{s, bold}` oder `{big}`) |
| `onInteractionGone(cardId)` | – | der Server meldet 410 für eine Interaktion |

### Module (Auswahl)

- `Settings.load()`, `paired()`, `hasServer()`, `setServer(addr)`, `setKey(key, device, name)`, `forgetKey()`, `forgetServer()`, `setUploadTcp(on)`, `parseAddress(text)`, `formatAddress()`; Werte in `Config`.
- `Net.init()`, `request(method, path, body, cb(ok, status, body, headers), extra)`, `fetch(path, cb, extra)`, `update()`, `wake()`, `hold()`, `keepWarm()`, `drop()`, `header(headers, name)`, `progress()`, `info()`; `Net.busy`, `Net.unauthorized`, `Net.last`, `Net.early`.
  - `Net.fetch` holt eine Datei in Teilen zu `Net.PART_SIZE` (8192) mit `Range` (Spec 003). Bleibt ein Teil nach dem Kopf `Net.STALL_MS` (4000 ms) ohne neues Byte stehen, endet er mit dem Empfangenen und der Abruf fragt ab dem tatsächlichen Stand weiter; ab dann geht jeder Teil über eine eigene Verbindung mit `Connection: close` (Schluss-Modus). `Net.closeParts` (zunächst `false`) bleibt danach für die Sitzung `true`, spätere Abrufe starten gleich so; die App darf es setzen oder zurücksetzen. Ein Teil ohne ein Byte Körper zählt als Versuch (`Net.PART_TRIES`), danach Fehler `"Stillstand"` (Spec 004).
  - `Net.info()` (laufende Anfrage) und `Net.last` (letzte): `path`, `method`, `phase`, `at`, `got`, `want`, `status`, `ms`, `err`, `early`; bei `Net.fetch` zusätzlich `part`, `stalls` (Anzahl unvollständiger Teile) und `close` (`true` im Schluss-Modus), in `Net.last` nach Erfolg und Fehler.
- `NetTcp.request(…)`, `update()`, `progress()`.
- `Outbox.load()`, `update()`, `addRecording(id, bytes, rate, endedAt, extra)`, `addChoice(card, value)`, `addCheck(card, item, action)`, `addInteraction(card, a)`, `status(id)`, `progress()`, `pending()`, `uploading()`, `hasRecording()`, `waiting()`; `Outbox.info`.
- `Recorder.start()`, `stop()`, `update()`, `level()`, `seconds()`, `maxSeconds()`, `recover()`; `Recorder.recording`, `processing`, `lastCodec`.
- `Opus.load()`, `update()`, `usable()`, `netTest(bytes, cb)`, `pollNetTest()`.
- `Netztest.start()`, `update()`, `onA()`, `close()`, `window()`; `Netztest.active`, `running`.
- `Pairing.begin(askAddress)`, `update()`, `draw()`, `onA()`, `spec()`, `invalidate()`; `Pairing.active`, `Pairing.onDone`.

Jeden Frame ruft die App `Net.update()`, `NetTcp.update()`, `Recorder.update()`, `Netztest.update()`, `Outbox.update()` und `Opus.update()` (die beiden letzten nicht während der Aufnahme bzw. des Netztests), während der Kopplung `Pairing.update()` und `Pairing.draw()`. Beim Start: `Settings.load()`, `Outbox.load()`, `Opus.load()`, `Recorder.recover()`, `Net.init()`. Ein kleines vollständiges Beispiel ist `example/source/main.lua`.

Voraussetzungen der App: die globale Tabelle `json` (SDK) und `CoreLibs/keyboard` für die Kopplung.

## Einbinden

Die App holt den Kern als Git-Submodul, z. B. unter `playdate/kern/` (das Repo ist öffentlich, Klonen braucht kein Token):

```bash
git submodule add https://github.com/merlinbecker/playdate-kern.git playdate/kern
git commit -m "Kern als Submodul"
```

Wer die App klont, holt den Kern mit:

```bash
git clone --recursive <url-der-app>
# oder nachträglich in einem bestehenden Klon
git submodule update --init
```

In der CI der App: `actions/checkout` mit `submodules: true`.

**Stand anheben.** Das Submodul zeigt auf einen festen Commit. Einen neuen Stand des Kerns holt die App bewusst:

```bash
git -C playdate/kern fetch origin
git -C playdate/kern checkout <commit oder origin/main>
git add playdate/kern
git commit -m "Kern auf <kurz-sha> angehoben"
```

Danach die Tests und den Build der App laufen lassen; Änderungen an Vorgaben oder Schnittstelle stehen in der Spec des Kerns.

## Build

**Lua.** Playdate löst `import` relativ zu `source/` auf, und `pdc` kompiliert nur `source/`. Die App legt deshalb einen symbolischen Link an und importiert über ihn:

```bash
ln -s ../kern/lua playdate/source/kern     # einmal, eingecheckt
```

```lua
import "kern/kern"
import "kernsetup"          -- Kern.setup{…} der App
import "kern/settings"
import "kern/net"
-- … nettcp, netztest, pairing, opus, recorder, outbox
```

`pdc` folgt dem Link (geprüft mit SDK 3.1.2); die Module landen in `main.pdz`, im `.pdx` bleibt ein leerer Ordner `kern/`. Wer `source/` kopiert (z. B. für einen Wegwerf-Build), nimmt `cp -RL`. Ohne symbolische Links (Windows ohne `core.symlinks`) den Ordner `lua/` vor dem Bauen nach `source/kern/` kopieren.

**C.** libopus liegt nicht im Repo. Die App lädt das gepinnte Release-Tarball (opus 1.5.2, SHA-256 `65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1`) nach `kern/c/third_party/` und baut:

```bash
make -C playdate/kern/c device-elf PLAYDATE_SDK_PATH=<sdk> OPUS_DIR=third_party/opus-1.5.2
cp playdate/kern/c/build/pdex.elf playdate/source/pdex.elf     # pdc macht daraus pdex.bin
```

Hat die App eigenen C-Code: `APP_SRC="<dateien>" APP_DEFS=-DKERN_APP_EVENTHANDLER` und im eigenen `eventHandler` `kern_opusrec_event(pd, event, arg)` aus `opusrec_pd.h` aufrufen.

**Prüfstand.** libopus nach `c/third_party/` laden, dann `make -C c/test OPUS_DIR=../third_party/opus-1.5.2 CC=gcc` und `bash c/test/ci-check.sh <arbeitsordner> <python mit numpy>` (braucht espeak-ng und libopus0). Dekodiert wird mit `c/test/opusdec.py`; eine App kann mit `OPUSDEC_DIR=<ordner>` auf den Decoder ihres Servers zeigen und prüft dann diesen. Die ganze CI steht in `.github/workflows/ci.yml`.

**Tests.** `python -m pytest -q tests` (lupa 2.8, pytest): Netz, Puffer, TCP, Opus mit einer Attrappe für `opusrec`, Konfiguration einer zweiten App (`test_kern.py`) und die Beispiel-App. Apps prüfen den Kern zusätzlich mit ihrer eigenen Konfiguration in ihren Tests.

**Beispiel-App.** Nach dem C-Build `cp c/build/pdex.elf example/source/` und `pdc example/source Kern-Beispiel.pdx`.

## Lizenz von libopus

Der C-Teil linkt libopus 1.5.2 (BSD-3-Clause, Xiph.Org Foundation u. a.) statisch ins `pdex.bin`. Wer ein `.pdx` weitergibt, muss den Lizenzhinweis von libopus beilegen bzw. nennen. Details und Wortlaut: [`docs/third-party/libopus.md`](docs/third-party/libopus.md).

## Lizenz des Kerns

MIT, siehe [LICENSE](LICENSE). libopus bleibt unter BSD-3-Clause (verträglich mit MIT), Hinweis in [`docs/third-party/libopus.md`](docs/third-party/libopus.md); dieser Hinweis gehört zu jedem weitergegebenen `.pdx`.
