# Create Commit

Erstelle aus den aktuellen Änderungen im Arbeitsverzeichnis einen Commit.

- Sieh dir `git status` und den Diff an und stage die Änderungen, die zu diesem Commit gehören.
- Message im Format `<type>(<scope>): <description>`, kurz und im Imperativ. Typen: `feat`, `fix`,
  `refactor`, `docs`, `style`, `test`, `chore`. Der Scope ist der betroffene Bereich, zum
  Beispiel `tickets`, `components` oder `admin`.
- Zeige die Message zur Bestätigung, dann erstelle den Commit.
- Keine Verweise auf die automatische Erstellung in der Message, etwa
  „Generated with [Claude Code](https://claude.ai/code)".
- Mit Argument (`/create_commit "custom message"`): diese Message verwenden.
