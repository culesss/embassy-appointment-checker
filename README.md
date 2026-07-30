# Embassy Appointment Checker

Prüft stündlich automatisch (via GitHub Actions – läuft in der Cloud, unabhängig
davon ob dein Laptop an ist), ob auf
https://appointment.afghanembassy.berlin/ ein "Passport"-Termin frei wird, und
schickt dir eine Push-Benachrichtigung aufs Handy (via ntfy.sh), sobald ein
Termin verfügbar ist.

## Einrichtung (einmalig, ~5 Minuten)

### 1. ntfy-App installieren (Push-Benachrichtigungen, kostenlos, kein Account nötig)
- Android: https://play.google.com/store/apps/details?id=io.heckel.ntfy
- iOS: https://apps.apple.com/app/ntfy/id1625396347
- In der App auf "+" tippen und folgendes **Thema** (Topic) abonnieren:

  ```
  h8enubw3m0qg21cxtdiyjk47
  ```

  ⚠️ Das Thema ist wie ein Passwort – nicht veröffentlichen, sonst können
  fremde Personen deine Benachrichtigungen mitlesen (der Name ist absichtlich
  zufällig, damit ihn niemand errät).

### 2. Neues GitHub-Repository erstellen
1. Gehe auf https://github.com/new
2. Name z. B. `embassy-appointment-checker`, Sichtbarkeit **Private**
3. Repository erstellen (ohne README/gitignore, ist schon vorhanden)

### 3. Diesen Ordner ins Repo pushen
Öffne PowerShell in diesem Ordner (`C:\Users\RomanMirzad\embassy-appointment-checker`) und führe aus:

```powershell
git init
git add .
git commit -m "Add embassy appointment checker workflow"
git branch -M main
git remote add origin https://github.com/<DEIN-GITHUB-USERNAME>/embassy-appointment-checker.git
git push -u origin main
```

### 4. Secret `NTFY_TOPIC` im Repo hinterlegen
1. Im Repo auf GitHub: **Settings → Secrets and variables → Actions → New repository secret**
2. Name: `NTFY_TOPIC`
3. Value: `h8enubw3m0qg21cxtdiyjk47`
4. Speichern

### 5. Fertig
Der Workflow (`.github/workflows/check-appointment.yml`) läuft jetzt automatisch
jede Stunde. Du kannst ihn auch manuell testen: Im Repo auf **Actions → Check
Embassy Appointment Availability → Run workflow**.

Sobald ein Termin frei ist, bekommst du eine Push-Nachricht aufs Handy mit
einem Link zur Buchungsseite – dann schnell sein, da Termine erfahrungsgemäß
sehr schnell wieder vergeben sind.

## Hinweise
- GitHub deaktiviert geplante (scheduled) Workflows automatisch, wenn ein
  Repository 60 Tage lang keine Aktivität hatte. Falls die Prüfung plötzlich
  aufhört: Actions-Tab öffnen und Workflow manuell neu aktivieren/auslösen.
- Das Skript prüft die nächsten 3 Monate. Passt du das an, ändere
  `MONTHS_TO_CHECK` in `check-appointment.sh`.
