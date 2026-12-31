<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# CLAUDE.md – gitmops (Docker-Compose-Reconciler)

Briefing für Claude Code auf der Debian-13-Test-VM. Alles im Repo ist auf Englisch: Commit-Messages, Code-Kommentare, README und übrige Doku, Variablen-, Funktions- und Dateinamen sowie Log- und Benachrichtigungstexte. Dieses Briefing bleibt auf Deutsch. Diese Ausnahme gilt nur für diese Datei und steht auch in `AGENTS.md` (Abschnitt „Language and tone“).

## Gemeinsame Richtlinien (AGENTS.md)

> These instructions extend the shared development guidelines in
> [waja/waja/AGENTS.md](https://github.com/waja/waja/blob/main/AGENTS.md).
> The central guidelines apply to this repository. Before making changes,
> retrieve and read the current shared `AGENTS.md`; the link alone does not load
> its instructions. This file documents repository-specific architecture,
> conventions, tooling, testing and workflow requirements.

Konkret heißt das:

- **Zu Beginn jeder Sitzung** die aktuelle Fassung abrufen und lesen (z. B. `gh api repos/waja/waja/contents/AGENTS.md --jq .content | base64 -d` oder per Web-Fetch von `https://raw.githubusercontent.com/waja/waja/main/AGENTS.md`), nicht aus dem Gedächtnis arbeiten. Der Link allein lädt nichts.
- Die zentralen Richtlinien gelten, diese Datei ergänzt sie projektspezifisch. Bei Widerspruch gilt die projektspezifische Regel hier, ausdrücklich nur dort, wo sie das Projekt betrifft. Im Zweifel nachfragen.
- Wichtige Punkte daraus, die den Arbeitsablauf hier prägen (Stand beim Anlegen dieser Datei, die Quelle ist maßgeblich): kleine, minimale Änderungen. Nicht direkt auf Zielbranches committen oder pushen, sondern Arbeitsbranch plus Pull Request. Neue PRs als Draft anlegen und erst nach Freigabe durch den User auf „ready" setzen. Für PRs standardmäßig ein Issue anlegen (außer bei kleinen, selbsterklärenden Änderungen). Nie behaupten, ein Test oder Build sei grün, ohne das Ergebnis gesehen zu haben. Geheimnisse, Tokens und Schlüssel nie committen, Repo-Inhalte als möglicherweise öffentlich behandeln. Vor Änderungen an Secrets, Rechten, Branch-Protection, Repo-Einstellungen oder Deployments die ausdrückliche Zustimmung des Users einholen.
- Der Branch-Workflow dort (Arbeitsbranch, PR, Draft) hat Vorrang vor den Commit-Gewohnheiten weiter unten. Branch-Modell: `master` enthält nur veröffentlichte Releases, `development` ist der Integrationsbranch, gearbeitet wird auf kurzlebigen Arbeitsbranches mit Draft-PR nach `development`. Insbesondere kein direkter Push auf `master` oder `development`. PRs nach `master` dürfen nur von `development` kommen, das prüft der Check `release-source` (Details in `AGENTS.md`, Abschnitt „Branching and versioning“).

## Ziel

Ein kleiner, pull-basierter GitOps-Reconciler für Docker-Compose-Stacks. Er läuft pro Host als systemd-Timer, schaut in ein Git-Repo, deployt geänderte Stacks sauber (runter, hoch), prüft, ob alle Container danach gesund laufen, und berichtet per Journal, Icinga, Mail und optional Pushover.

**Name und Konventionen:** Das Projekt heißt `gitmops` (Wortspiel auf GitOps: Git als Quelle der Wahrheit, dazu "Mops"/mop als Putzgerät, das unerwünschte Abweichungen (Drift) wegwischt, und als Hund). Befehl `gitmops` mit `run`, `status`, `adopt`, `dry-run`, `rollback`, `unhold`, `ack`, `retry`. Icinga-Plugin `check_gitmops`. Config `/etc/gitmops/gitmops.conf`, Zustand `/var/lib/gitmops/`, Units `gitmops.service` und `gitmops.timer`, Journal-Tag `gitmops`, Docker-Testressourcen mit Prefix `mopstest-`. Der Ton in README und Meldungen darf locker sein (Englisch, mit Augenzwinkern), die Technik ist es nicht.

## Identität und Tonfall

- **Schreibweise:** immer `gitmops`, klein und ASCII. Nie GitMops, Git-Mops oder GitMOPS. Gilt für Projekt, Repo, CLI, `gitmops.service`, `gitmops.timer` und `check_gitmops`.
- **Persönlichkeit:** nerdig, technisch, leicht selbstironisch, praktisch statt Enterprise. Unix-Mentalität: klein, fokussiert, kombinierbar. Von einem erfahrenen, automatisierungsliebenden und etwas faulen Sysadmin gebaut.
- **Tagline (README, `--help`):** "Your stacks, swept into shape." Alternative: "Stop mopping up manually."
- **Abgrenzung (README, erster Absatz):** gitmops ist kein Docker-Orchestrator, keine Management-Plattform und kein Ersatz für Portainer oder Komodo. Es macht genau eine Sache: Docker-Compose-Stacks mit ihrem in Git definierten Sollzustand in Einklang halten.
- **Ton in Ausgaben:** CLI-Meldungen, Logs und Doku bleiben sachlich und präzise. Der Humor sitzt sparsam in README, Tagline und `--help`, nie in Fehlermeldungen, die jemand um 3 Uhr nachts lesen muss.
- **Maskottchen (optional, nicht jetzt):** ein kleiner Mops mit Wischmopp, alternativ ein Mopp, dessen Borsten wie Git-Branches aussehen. Minimal und unixig, kein Enterprise-SaaS-Look. Kein Logo ohne ausdrückliche Anfrage.

Bewusst **nicht** gewollt: Web-UI, Datenbank, Daemon mit Docker-Socket im Container, Portainer/Komodo-Ersatz. Reines Bash plus systemd.

## Zwei Repos

- **Dieses Repo (Tool):** Reconciler, Icinga-Plugin, systemd-Units, Tests, Doku. Generisch, **ist öffentlich** (`waja/gitmops` auf GitHub). Enthält keine echten Stacks, nur Testfixtures unter `tests/`.
  - **Regel: Dieses Repo wird immer so behandelt, als wäre es öffentlich einsehbar** (auch wenn die Sichtbarkeit sich ändern sollte), damit nie etwas aufgeräumt werden muss. Das gilt für alles, was committet wird: Code, Doku, Commit-Messages, Issues und PRs, Testfixtures, Beispiel-Configs, Git-Historie.
  - Nicht ins Repo gehören: echte Hostnamen, Domains, IP-Adressen, E-Mail-Adressen, Zugangsdaten, Tokens, Schlüssel, `secrets.env`, echte Stack-Configs oder Logs mit solchen Daten. Beispiele nutzen Platzhalter (`example.org`, `host01`, `192.0.2.0/24`, `user@example.org`).
  - Die Historie lässt sich nicht sauber nachträglich bereinigen. Was einmal committet wurde, gilt als veröffentlicht. Im Zweifel vorher fragen, nicht committen.
  - Vor jedem Commit kurz prüfen (`git diff --staged`), ob etwas Privates drinsteht.
- **Stacks-Repo (Konfiguration, privat, separat):** Layout siehe unten. Wird vom Reconciler ausgecheckt.

## Ausgangslage beim User (Produktiv, nicht auf dieser VM nachbauen, aber Layout respektieren)

- Alle Stacks liegen unter `/srv/docker/<stack>/`, ein Unterverzeichnis pro Stack.
- In jedem Stack gibt es `container.conf/` mit `docker-compose.yml`, `production.yml` und `.env`.
- Im Stack-Verzeichnis liegen Symlinks `.env` und `docker-compose.yml` auf die Dateien in `container.conf/`.
- `data/` enthält die Bind-Mount-Volumes in Unterverzeichnissen. **`data/` darf vom Reconciler nicht angefasst werden.** Es gibt genau zwei Ausnahmen, beide nur für Stacks mit Opt-in für die Datenkopie (siehe Ablauf, Schritt 5): lesend die Kopie zwischen `down` und `up`, schreibend der manuelle Restore mit `gitmops rollback <stack> --with-data`. Sync, Deploy, automatischer Rollback, `retry`, `dry-run` und der Timer schreiben nie nach `data/`. `secrets.env` bleibt in jedem Fall unberührt.
- Pro Host läuft mindestens Watchtower (Fork `nicholas-fedor/watchtower`) und meist Traefik. Mehrere Hosts.
- Bisher gab es teils `*.service`-Units pro Stack. Das entfällt: Boot-Start über `restart: unless-stopped`, Start und Stopp durch den Reconciler.
- Monitoring: Icinga-Agent auf jedem Host.

## Zielbild Stacks-Repo (Monorepo)

```
hosts/<hostname>/<stack>/container.conf/
    docker-compose.yml
    production.yml
    .env              # nur nicht geheime Werte
renovate.json
```

- `<hostname>` ist `hostname -s` des jeweiligen Hosts. Jeder Host sieht nur sein Unterverzeichnis.
- **Secrets stehen nicht im Repo.** Sie liegen lokal in `/srv/docker/<stack>/secrets.env` (root:root, 0600) und werden in Compose per `env_file` mit `required: false` eingebunden. Existiert die Datei, gibt der Reconciler sie zusätzlich nach `.env` als `--env-file` an Compose, damit auch Platzhalter wie `${MYSQL_PASSWORD}` gefüllt werden. Er schreibt sie nie. SOPS/age bleibt eine spätere Option.
- Image-Tags sind **exakt gepinnt** (z. B. `traefik:3.8.2`). Renovate hebt sie an. Watchtower bleibt nur für unkritische, zustandslose Container per Opt-in-Label (`WATCHTOWER_LABEL_ENABLE=true`).
- Ausnahme von der Pin-Regel: Container mit dem Watchtower-Label dürfen bewegliche Tags ohne Patch-Version nutzen (z. B. `traefik:v3.8`), die Patches holt dann Watchtower.

## Anforderungen an den Reconciler (`bin/gitmops`)

Konfiguration in `/etc/gitmops/gitmops.conf` (Beispiel in `etc/gitmops.conf.example`): Repo-URL, Branch, Pfad zum Klon (`/var/lib/gitmops/repo`), `STACK_ROOT=/srv/docker`, Host-Name (Default `hostname -s`), Timeouts (`WAIT_TIMEOUT`, Karenzzeit `GRACE_SECONDS`), optionaler Veto-Hook (`VETO_HOOK`, `VETO_TIMEOUT`), Mail- und Pushover-Einstellungen.

Ablauf pro Lauf:

1. `flock` gegen parallele Läufe. Lauf beendet sich still, wenn bereits einer aktiv ist.
2. `git fetch`, dann nur Fast-Forward. Kein `git pull` mit Merge. Wenn der Remote nicht erreichbar ist: Status `fetch_failed`, kein Eingriff in laufende Stacks.
3. Für jeden Stack unter `hosts/<host>/`: Tree-Hash des Verzeichnisses (`git rev-parse HEAD:hosts/<host>/<stack>`) mit dem zuletzt erfolgreich deployten Hash in `/var/lib/gitmops/state/<stack>.json` vergleichen. Gleich bedeutet nichts tun. Neu bedeutet deployen.
4. Reihenfolge: Stacks laufen sequentiell. Zuerst die Prioritätsstacks aus `STACK_ORDER_FIRST` (Default: `traefik watchtower`, in dieser Reihenfolge), danach alle übrigen alphabetisch. Das gilt für Neuinstallation und Updates gleichermaßen. Grund: Traefik legt das externe Netzwerk an, das die anderen Stacks nutzen. Endet ein Prioritätsstack nach Rollback weiterhin mit `failed`, werden die übrigen Stacks in diesem Lauf nicht angefasst und mit Status `skipped` markiert (CRIT bleibt am Prioritätsstack). Fehlt ein Prioritätsstack im Host-Verzeichnis, wird er übersprungen, das ist kein Fehler.
5. Deploy eines geänderten Stacks:
   - Dateien nach `/srv/docker/<stack>/container.conf/` synchronisieren (`rsync` nur dieses Verzeichnis, `data/` und `secrets.env` bleiben unberührt) und die Symlinks `.env` und `docker-compose.yml` sicherstellen.
   - Alle `docker compose`-Aufrufe verwenden beide Dateien und den Stack-Ordner als Projektverzeichnis: `docker compose --project-directory /srv/docker/<stack> -p <stack ohne Punkte> -f container.conf/docker-compose.yml -f container.conf/production.yml`. Ohne `--project-directory` läge `./data` in `container.conf/`. `-p` legt den Projektnamen fest, damit kein `name:` und kein `COMPOSE_PROJECT_NAME` einen anderen Stack trifft.
   - Fehlt `production.yml` im Repo: kein Neustart, Status `invalid`, mit dem Vorschlag, eine leere Datei zu committen.
   - `docker compose config -q` als Validierung. Bei Fehler oder wenn eine Variable nicht gesetzt ist (Compose würde nur warnen und einen leeren Wert einsetzen): kein Neustart, Status `invalid`.
   - `docker compose pull`. Bei Fehler: kein Neustart, Status `pull_failed`.
   - `docker compose down` (ohne `-v`), danach `docker compose up -d --wait --wait-timeout <N>`. Bei Stacks mit Opt-in für die Datenkopie liegt die Kopie von `data/` zwischen `down` und `up` (siehe unten).
   - Health-Gate mit Soak-Zeit: `--wait` reicht nicht, ein Container kann den Moment bestehen und Sekunden später ausfallen. Nach `up --wait` werden **alle** Container des Stacks `GRACE_SECONDS` lang beobachtet (Baseline direkt nach `up`, Abfrage nur über `docker inspect`). Das Gate schlägt fehl, sobald ein Container nicht mehr `running` ist, sein `RestartCount` über der Baseline liegt, `unhealthy` meldet oder verschwindet. Das gilt auch für Container mit Healthcheck. `GRACE_SECONDS=0` schaltet die Soak-Zeit ab. Absichtlich beendete Einmal-Container (Exit 0, `restart: "no"`) lassen das Gate nicht fehlschlagen. Details im Issue #40.
   - **Veto-Hook (optional):** Ein lokales Script, das nach bestandenem Health-Gate läuft, bevor der Stack als `ok` gespeichert wird. Aufruf: `<VETO_HOOK> <stack> <alter-commit> <neuer-commit>`. Exit ungleich 0, ein Signal oder das Timeout (`VETO_TIMEOUT`) gelten als Veto und lösen denselben Rollback aus wie ein fehlgeschlagenes Gate. Der Pfad kommt **nur** aus der lokalen Config, nie aus dem Stacks-Repo, der Umgebung oder einer Stack-Datei, und der Hook besteht dieselben Rechteprüfungen wie die Config-Datei, bei jedem Lauf vor dem ersten Deploy. Der Aufruf läuft ohne Shell mit minimaler Umgebung unter `timeout`. `dry-run` führt den Hook nie aus. Alles Weitere (Umgebung, Journal-Ausgabe, Verhalten bei `retry` und nach einem Rollback) steht im Issue #41 und `docs/open-questions.md`.
   - Bei Fehlschlag (Health-Gate oder Veto): Rollback auf die vorherigen Dateien (Backup vor dem Sync), `down`, `up`, erneute Prüfung. Status `rolled_back`, bei erneutem Fehler `failed`.
   - **Kein Dauerlauf bei Fehlern:** Nach `rolled_back` oder `failed` bleibt der Stack auf dem letzten laufenden Stand. gitmops merkt sich den fehlgeschlagenen Tree-Hash und versucht ihn erst wieder, wenn sich der Tree dieses Stacks im Git ändert. Bei `invalid` und `pull_failed` wurde auf dem Host nichts neu gestartet, dort wird bei jedem Lauf neu versucht.
   - **Quittieren in gitmops:** `gitmops ack <stack>` nimmt einen bekannten Fehler (`failed` oder `rolled_back`) zur Kenntnis. Das heißt nicht, dass der Stack gesund ist. Der Deploy-Status bleibt `failed` bzw. `rolled_back`, die Quittierung wird getrennt im State gespeichert (Tree-Hash und Zeit). Das Monitoring meldet OK, solange sie gültig ist. Quittiert wird in gitmops und nicht in Icinga, sonst gehen weitere Probleme unter. Die Quittierung entfällt bei jedem neuen Fehler, auch wenn der Tree gleich bleibt (z. B. ein erneuter, wieder fehlgeschlagener Versuch), und wenn sich der Tree ändert.
   - **Erneuter Versuch ohne Git-Änderung:** Ein Fehler kann eine äußere Ursache haben, die ohne Änderung im Git verschwindet. Dafür gibt es den ausdrücklichen Befehl `gitmops retry <stack>`: Er deployt denselben fehlgeschlagenen Tree erneut, mit dem normalen Ablauf (Validierung, Health-Gate, Rollback). Hat der Stack einen `held`-Status, hebt `retry` ihn nicht auf (das macht `unhold`). Ein erneuter Fehler hebt eine bestehende Quittierung auf.
6. Neue Stacks im Repo werden angelegt und gestartet. **Entfernte Stacks werden nicht automatisch gelöscht oder gestoppt.** Sie erscheinen als Status `orphan` (WARN). Aufräumen macht der Mensch.
7. Erststart auf einem bereits laufenden Host: Befehl `gitmops adopt` schreibt den aktuellen Zustand als deployt, ohne etwas neu zu starten.
8. Befehle: `run` (Default), `status`, `adopt [<stack>]`, `dry-run` (zeigt, was passieren würde), `rollback <stack> [--to <commit>] [--with-data]`, `unhold <stack>`, `ack <stack>` und `retry <stack>`.
9. **Manueller Rollback** (`gitmops rollback <stack>`), zusätzlich zum automatischen Rollback bei fehlgeschlagenem Health-Gate:
   - Ohne `--to` geht es zurück auf den zuletzt erfolgreich deployten Stand vor dem aktuellen. Dieser Stand liegt als lokales Backup unter `/var/lib/gitmops/backups/<stack>/` (die letzten 3 Stände, konfigurierbar), unabhängig vom Git-Remote. Mit `--to <commit>` wird das Stack-Verzeichnis aus diesem Commit des lokalen Klons genommen. Existiert der Commit nicht (mehr), bricht der Befehl ab, ohne etwas anzufassen.
   - Ablauf wie beim normalen Deploy: validieren, Dateien synchronisieren (`data/` und `secrets.env` unberührt, außer `data/` mit `--with-data`), `down`, `up -d --wait`, Health-Gate. Schlägt das Health-Gate fehl, wird auf den Stand vor dem Rollback zurückgegangen und der Befehl endet mit Fehlercode.
   - **Hold:** Nach einem manuellen Rollback markiert gitmops den Stack als `held` und merkt sich den Tree-Hash, von dem aus zurückgerollt wurde. Solange das Repo für diesen Stack noch denselben Tree-Hash hat, überspringt `run` den Stack. Sonst würde der nächste Timer-Lauf das Rollback sofort wieder rückgängig machen. Sobald ein neuer Commit den Tree-Hash ändert, wird der Hold automatisch aufgehoben. Mit `gitmops unhold <stack>` hebst du ihn von Hand auf.
   - `--dry-run` zeigt vorab, auf welchen Stand zurückgerollt würde.
   - Eine Meldung (Journal, Mail, Pushover) mit Stack, alter und neuer Tree-Hash und dem Benutzer, der den Befehl ausgeführt hat.
   - **Datenkopie und Restore (opt-in pro Stack, eigenes Issue #42):** Für Stacks mit Opt-in wird `data/` bei jedem Deploy zwischen `down` und `up` kopiert (Stack steht, die Kopie ist konsistent). Die Kopie gehört zu Tree-Hash und Commit des Stands, der gerade verlassen wird. Der Deploy läuft nur weiter, wenn die Kopie vollständig ist, sonst bleibt nichts Halbes zurück. Der Restore passiert **nur von Hand** mit `gitmops rollback <stack> --with-data`: Er stellt zusätzlich zu den Dateien `data/` aus der Kopie des Zielstands wieder her, verweigert ohne passende Kopie und braucht den gestoppten Stack. Nie automatisch: weder der automatische Rollback noch `retry` noch der Timer schreiben nach `data/`. `dry-run` zeigt, welche Kopie genommen würde, und ändert nichts. Kopien sind nur für den Eigentümer lesbar (0700), Inhalte von `data/` erscheinen nie in Log, Mail oder Pushover. Werkzeug, Speicherort, Retention, Platzprüfung und Aktivierung sind offen und stehen in `docs/open-questions.md`. Nicht vor Deploy, Rollback und manuellem Rollback umsetzen.

Technische Vorgaben: `set -euo pipefail`, ShellCheck ohne Befunde, Logging über `logger -t gitmops` ins Journal (eine Zeile pro Ereignis, mit Stack-Name und Commit), Ausgabe nie mit Secrets. Docker-Compose-v2-Plugin (`docker compose`).

## Icinga (`bin/check_gitmops`)

Nagios-Plugin-Konvention (Exit 0 OK, 1 WARN, 2 CRIT, 3 UNKNOWN, eine Zeile Ausgabe plus Perfdata). Liest `/var/lib/gitmops/state/*.json`.

- CRIT: ein Stack mit `failed`, `invalid`, `pull_failed`, `rolled_back` oder letzter erfolgreicher Lauf älter als konfigurierbarer Schwellwert. Ausnahme: ein mit `gitmops ack` quittierter Stack (`failed` oder `rolled_back`) meldet OK, bis sich sein Tree ändert oder ein neuer Fehler auftritt.
- CRIT zusätzlich bei `skipped` (Folge eines fehlgeschlagenen Prioritätsstacks).
- WARN: `held` (Stack nach manuellem Rollback eingefroren), `orphan`, `fetch_failed`, oder Repo hat neuen Commit, der noch nicht übernommen wurde (länger als N Minuten).
- UNKNOWN: Statusverzeichnis fehlt.
- Läuft lokal per Icinga-Agent (CheckCommand mit `command_endpoint`). Lege eine Beispiel-Definition in `docs/icinga.md` ab.

## Benachrichtigungen

Zwei Module, einzeln in der Config schaltbar:

- **Mail** über den lokalen MTA (`sendmail`/`mail`). Standardmäßig für alle Ereignisse (Deploy ok, Fehler, Rollback).
- **Pushover** per HTTPS-API (curl). Standardmäßig nur bei Fehler und Rollback. Token und User-Key in `/etc/gitmops/secrets` (0600), nie im Repo oder Log.

Beide sind per Default aus, bis sie in der Config aktiviert sind. Ein Fehler beim Senden darf den Reconciler nie abbrechen, er wird nur geloggt.

## systemd

`systemd/gitmops.service` (Type=oneshot) und `systemd/gitmops.timer` (alle 5 Minuten, `Persistent=true`, `RandomizedDelaySec` klein). Dazu `install.sh`, der Skripte nach `/usr/local/bin`, Units nach `/etc/systemd/system` und Config-Beispiele nach `/etc/gitmops` kopiert. Keine Aktivierung ohne ausdrücklichen Befehl.

## Renovate (im Stacks-Repo)

`renovate.json` mit:
- Docker-Compose-Manager auch für `production.yml` (Dateimuster entsprechend setzen, Optionsname gegen die aktuelle Renovate-Doku prüfen).
- Gruppierung gleicher Abhängigkeiten über alle Hosts in einem PR.
- Patch-Updates: Automerge mit `minimumReleaseAge` von 2 Tagen. Minor und Major: manuelle Freigabe.
- Datenbank-Images nie automatisch mergen.
- Ein Beispiel-Stacks-Repo mit dieser Datei liegt unter `tests/fixtures/stacks-repo/`.

## Tests

1. **Unit-Tests mit Docker-Mock** (`bats`, ein Fake-`docker` im PATH): kein Änderung bedeutet No-op, eine Änderung betrifft nur diesen Stack, ungültige Compose-Datei verursacht keinen Neustart, automatischer Rollback-Pfad, manueller Rollback (Standard, `--to`, unbekannter Commit, Health-Gate-Fehler beim Rollback), kein erneuter Versuch desselben fehlgeschlagenen Trees, `retry` (gleicher Tree wird erneut deployt, auch bei erneutem Fehler), `ack` (Deploy-Status bleibt, Monitoring meldet OK) und sein Entfallen bei neuem Tree oder neuem Fehler, Hold und automatisches Aufheben bei neuem Commit, `unhold`, Lock, `data/` und `secrets.env` bleiben unangetastet (außer `data/` bei `rollback --with-data`), Soak-Zeit (Neustart, `unhealthy`, Exit und Verschwinden eines Containers während der Karenzzeit führen zum Rollback, `GRACE_SECONDS=0`, Einmal-Container), Veto-Hook (Exit 0, Exit ungleich 0, Signal, Timeout, Argumente, Pfad aus Repo oder Umgebung ignoriert, Rechteprüfungen, minimale Umgebung, nicht erneut nach Rollback, `retry` führt ihn aus, `dry-run` nicht), Datenkopie (nur mit Opt-in, Reihenfolge `down`, Kopie, `up`, unvollständige Kopie, Restore nur mit `--with-data`, nie automatisch), Orphan-Erkennung, `adopt`, Plugin-Exitcodes und Perfdata, Benachrichtigungen (gemockt, Secrets nie im Log).
2. **Integrationstest** (`tests/integration.sh`) mit echtem Docker und einem lokalen bare Git-Repo als Origin. Drei Mini-Stacks:
   - `ok-health`: kleiner Webserver mit funktionierendem Healthcheck.
   - `broken`: Healthcheck schlägt absichtlich fehl, erwartet Rollback und CRIT.
   - `nohealth`: Container ohne Healthcheck, prüft die Running/Restart-Logik.
   Das Skript simuliert Commits, ruft den Reconciler auf und prüft Zustand, Status-JSON und Plugin-Ausgabe.
3. Mit `--help` und `dry-run` darf nie etwas verändert werden.

## Arbeitsregeln

- Arbeite nur auf dieser Test-VM.
- **Ohne Rückfrage erlaubt:** das Projektverzeichnis, Temp-Verzeichnisse unter `/tmp/mopstest/` (Tests legen ihre Arbeitsverzeichnisse mit `mktemp -d -p /tmp/mopstest` an) und Docker-Ressourcen (Container, Netzwerke, Volumes) mit dem Prefix `mopstest-`. Tests müssen so gebaut sein, dass sie mit konfigurierbaren Pfaden (`STACK_ROOT`, `STATE_DIR`, `CONF_DIR`, Config-Datei per Option) in einem Temp-Verzeichnis laufen und keine echten Systempfade brauchen.
- **Vorher anfragen** (kurz sagen, was und warum): jeder Zugriff außerhalb davon, vor allem `/etc`, `/usr/local`, `/var/lib`, `/srv`, `/etc/systemd/system`, Paketinstallation mit `apt`, Änderungen an der Docker-Konfiguration, Netzwerk- oder Firewall-Einstellungen und alles, was andere Docker-Ressourcen berührt. Der Test von `install.sh` gehört dazu.
- **Nie lesen oder ausgeben:** private Schlüssel unter `~/.ssh`, Tokens, API-Keys und Inhalte von `secrets.env`. Git benutzt den Deploy-Key selbst, du brauchst ihn nicht zu öffnen.
- Keine echten Secrets, Schlüssel oder Produktivdaten. Der Deploy-Key ist nur für das Testrepo.
- Kleine Commits mit aussagekräftigen englischen Messages. Nach jedem abgeschlossenen Schritt Tests laufen lassen.
- Keine Features über diese Liste hinaus ohne Rückfrage (kein UI, keine Datenbank, kein Daemon).
- Offene Entscheidungen sammelst du in `docs/open-questions.md` statt sie zu raten.

## Claude-Code-Einstellungen (`.claude/settings.json`)

Lege diese Datei als erstes im Repo an (Schritt 0 der Reihenfolge) und committe sie. Sie ist die technische Entsprechung der Arbeitsregeln oben.

- `acceptEdits` genehmigt Dateiänderungen im Projektverzeichnis und in `/tmp/mopstest` automatisch (dort darf gearbeitet werden, siehe `additionalDirectories`).
- **allow:** Git-Alltag, `docker compose`, lesende Docker-Befehle, `shellcheck`, `bats`, `jq` und die Testskripte.
- **ask:** alles, was das System oder fremde Docker-Ressourcen berührt (`sudo`, `apt`, `systemctl`, `curl`, `rsync`, `rm -r`, `docker rm/stop/volume/network/system/run/exec`) sowie riskantes Git (Force-Push, `reset --hard`, `clean`).
- **deny:** private SSH-Schlüssel, `secrets.env`, Schreibzugriffe auf `/etc`, `/usr` und `/boot` über die Datei-Tools, und die offensichtlichsten zerstörerischen `rm`-Befehle.
- Regeln werden in der Reihenfolge deny, ask, allow ausgewertet. Die erste passende gewinnt.

Grenzen, damit niemand der Datei zu viel zutraut: Bash-Regeln gelten für den Befehlstext. `/usr/bin/rm` oder `bash -c '...'` umgehen sie, und auch ein Befehl wie `cat` kann Pfade lesen, ohne dass eine `Read`-Regel greift. Die Datei senkt das Risiko und die Zahl der Rückfragen, ersetzt aber nicht die VM mit Snapshot. Wer harte Grenzen will, nutzt zusätzlich das Sandboxing von Claude Code.

Pflege: Regeln darfst du **verschärfen oder um unkritische, häufig genutzte Befehle erweitern** und dabei den Grund im Commit nennen. **Lockern** (Regeln aus `ask` oder `deny` entfernen oder in `allow` verschieben) nur nach ausdrücklicher Rückfrage beim User.

```json
{
  "permissions": {
    "defaultMode": "acceptEdits",
    "additionalDirectories": ["/tmp/mopstest"],
    "allow": [
      "Bash(git status *)",
      "Bash(git diff *)",
      "Bash(git log *)",
      "Bash(git show *)",
      "Bash(git add *)",
      "Bash(git commit *)",
      "Bash(git branch *)",
      "Bash(git switch *)",
      "Bash(git checkout *)",
      "Bash(git restore *)",
      "Bash(git fetch *)",
      "Bash(git pull *)",
      "Bash(git push *)",
      "Bash(git init *)",
      "Bash(git archive *)",
      "Bash(git rev-parse *)",
      "Bash(docker compose *)",
      "Bash(docker ps *)",
      "Bash(docker inspect *)",
      "Bash(docker logs *)",
      "Bash(docker info *)",
      "Bash(docker version *)",
      "Bash(shellcheck *)",
      "Bash(bats *)",
      "Bash(bash -n *)",
      "Bash(jq *)",
      "Bash(chmod +x *)",
      "Bash(mkdir -p /tmp/mopstest*)",
      "Bash(mktemp -d -p /tmp/mopstest*)",
      "Bash(./tests/*)",
      "Bash(tests/*)"
    ],
    "ask": [
      "Bash(git push --force *)",
      "Bash(git push -f *)",
      "Bash(git reset --hard *)",
      "Bash(git clean *)",
      "Bash(sudo *)",
      "Bash(apt *)",
      "Bash(apt-get *)",
      "Bash(systemctl *)",
      "Bash(journalctl *)",
      "Bash(curl *)",
      "Bash(wget *)",
      "Bash(rsync *)",
      "Bash(rm -r *)",
      "Bash(rm -rf *)",
      "Bash(rm -fr *)",
      "Bash(docker rm *)",
      "Bash(docker rmi *)",
      "Bash(docker kill *)",
      "Bash(docker stop *)",
      "Bash(docker volume *)",
      "Bash(docker network *)",
      "Bash(docker system *)",
      "Bash(docker image *)",
      "Bash(docker run *)",
      "Bash(docker exec *)"
    ],
    "deny": [
      "Read(~/.ssh/**)",
      "Edit(~/.ssh/**)",
      "Read(**/secrets.env)",
      "Read(//etc/gitmops/secrets)",
      "Edit(//etc/**)",
      "Edit(//usr/**)",
      "Edit(//boot/**)",
      "Bash(rm -rf /)",
      "Bash(rm -rf /*)",
      "Bash(rm -rf ~)",
      "Bash(rm -rf ~/*)"
    ]
  }
}
```

## Reihenfolge

0. `.claude/settings.json` anlegen (siehe oben) und committen.
1. Repo-Gerüst, `gitmops.conf.example`, `install.sh`, systemd-Units.
2. Reconciler-Kern mit `dry-run`, `status`, `adopt`, Unit-Tests mit Mock.
3. Deploy, Health-Gate und Rollback, Integrationstest.
4. Icinga-Plugin und `docs/icinga.md`.
5. Mail und Pushover.
6. Beispiel-Stacks-Repo mit `renovate.json`.
7. README (Englisch) mit Installation, Konfiguration und Betrieb.

## Offene Punkte

- Branch-Modell (entschieden): `master` nur für Releases, `development` als Integrationsbranch, Arbeit auf Arbeitsbranches mit Draft-PR. Der Default-Branch des GitHub-Repos ist `development`. `Bash(git push *)` in `.claude/settings.json` bleibt erlaubt, die Regel „kein direkter Push auf Zielbranches" gilt trotzdem.

- Weitere Abhängigkeiten zwischen Stacks außer Traefik und Watchtower (z. B. Datenbank vor Anwendung) sind nicht vorgesehen. Falls nötig, später als optionale Datei `depends` pro Stack.
- SOPS/age für Secrets im Repo: später.
- Verhalten bei Deploy von Traefik selbst (kurze Downtime für alle anderen Stacks, da Traefik zuerst neu startet) in der README dokumentieren.
- Datenkopie (#42): Werkzeug, Speicherort, Retention, Platzprüfung, Aktivierung und weitere Punkte stehen in `docs/open-questions.md` und werden vor der Umsetzung entschieden, nicht geraten.
- Test für die Reihenfolge ergänzen: Traefik und Watchtower vor allen anderen, Abbruchverhalten (`skipped`) bei fehlgeschlagenem Prioritätsstack.
