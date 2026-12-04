# Contributing to Lalabase

Thank you for your interest in Lalabase. It is an open-source, privacy-first
project and knowledge platform for small service businesses, and it gets better
with every bug report and idea.

By participating, you agree to abide by our [Code of Conduct](CODE_OF_CONDUCT.md).

## Issues and pull requests

Lalabase welcomes issues and pull requests from anybody. Only the maintainer
merges: nobody else has write access to this repository, and `main` takes
changes only through a pull request with every check green.

Issues help as much as code:

- **Report bugs.** Open an issue with clear steps to reproduce, what you expected,
  and what happened instead.
- **Suggest features.** Open an issue describing the problem you want solved (the
  *why*), not only the solution. For a larger change, open the issue before you
  write the code: we can then agree on the way before you spend the time.
- **Point out documentation gaps and translation errors.** Lalabase ships German and
  English; tell us where a text is wrong, unclear or missing in either language.

> ⚠️ **Security issues are different.** Please do **not** open a public issue or
> pull request for a security vulnerability. Follow our [Security Policy](SECURITY.md)
> instead.

## License of your contribution

Lalabase is licensed under the AGPLv3. A contribution comes in under the
**Apache License 2.0 as well**, so the project stays simple to license and to
maintain. You say so in the history, no form and no email:

- **End every commit message with the line `License: Apache-2.0`.** With it you
  license that commit under the Apache License 2.0, in addition to the project's
  license, and you confirm that the code is yours to give. The check
  `license-line` turns red on a commit of yours without the line; add it with
  `git rebase -i` and `reword`, then push again.
- **Make sure the code is yours to give.** If you are employed, code you write as
  part of your job may belong to your employer. Clear this with them first.
- **Contribute only your own work.** No code copied from other projects or from
  Q&A sites, and no icons from other icon sets. Code an AI assistant writes for
  you is your responsibility: read it, and do not keep anything that reproduces
  someone else's code.

## Opening a pull request

1. **Fork the repository** and work on a branch of your fork.
2. **Commit with your GitHub noreply address** (`git config user.email` in your
   clone). A private address becomes public with every commit, and the leak check
   fails on it.
3. **Keep the diff free of anything private:** no keys, tokens, `.env` files, real
   host names, customer data or local paths. Test data is invented, and addresses
   use `example.com`.
4. **Write commit messages in English**, in the imperative, with one line on what
   and why, and the line `License: Apache-2.0` at the end.
5. **Follow the conventions in [CLAUDE.md](CLAUDE.md)** and in the directory notes
   (`app/**/CLAUDE.md`): tenant boundaries, actors for writes, every text in German
   and English, a failing test before a bug fix. Claude Code loads these files on
   its own.
6. **New dependencies need a permissive license** (MIT, Apache-2.0, BSD, ISC; the
   full list is in [CLAUDE.md](CLAUDE.md), section "Third-party licenses").
   Vendored files also need an entry in
   [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt).
7. **Open the pull request against `main`** and fill in the template.

### What happens then

- **The checks run once the maintainer has approved them.** GitHub runs the
  workflows of a first pull request from outside only after that click. A red
  RuboCop or Brakeman run means a new finding, not old debt.
- **The leak check runs in two parts.** A pull request from a fork gets no secret
  from GitHub, so the job `leaks` checks everything that needs none and says so.
  The rest needs a key only the maintainer has: after reading your diff, the
  maintainer starts it, and it sets the status `leak-words`. Each new push needs
  it again. A missing `leak-words` on your pull request is therefore not your
  fault and needs nothing from you.
- **The maintainer reviews and merges**, or explains why not. A pull request
  that has to change a lot may be closed with a note, and an issue is the better
  place to agree on the way first.

## Forks

The AGPLv3 lets you fork Lalabase and change it for your own use. If you run a
modified version as a network service, the license requires you to offer its
source code to your users. The setup below is the supported way to run it locally.

## Development Setup

**Prerequisites**

- Ruby (see [`.ruby-version`](.ruby-version))
- PostgreSQL 14+ with the [`pgvector`](https://github.com/pgvector/pgvector)
  extension (used for AI/embedding features)
- Node.js (for asset tooling and Bootstrap icon fonts)

**Getting started**

```bash
git clone https://github.com/lalabase/lalabase.git
cd lalabase

bundle install
npm install
npm run copy:fonts          # copy Bootstrap icon fonts into public/fonts

bin/rails db:setup          # create, load schema, and seed
bin/rails tailwindcss:build # build the Tailwind stylesheet
bin/build-tree-sitter-parsers # grammars for the code import (needs a C compiler)

bin/dev                         # Tailwind watcher + Solid Queue
bin/rails server -b 0.0.0.0     # the web server, in a second terminal
```

`bin/dev` does not start the web server, so both processes are needed.
Without a `DATABASE_URL`, Rails connects to the local PostgreSQL as `postgres`
with the password `postgres`; set `DATABASE_USERNAME` and `DATABASE_PASSWORD`
for other credentials. No key or `.env` file is needed for development.

The seeds create a small demo: sign in at <http://localhost:3000> as
`anna@example.com` with the password `lalabase-demo`.

> 💡 To run a release instead of working on the code, use the Docker setup in the
> [README](README.md#self-host-with-docker).

### Checks

A pull request has to pass the same checks CI runs:

```bash
bundle exec rspec spec/path/to/your_spec.rb   # the specs you wrote or touched
script/guards                                 # the specs of the CI job `guards`
bundle exec rubocop                           # Ruby style, against a frozen baseline
bundle exec brakeman                          # security scanner, against a frozen baseline
npm test                                      # JavaScript unit tests
```

`script/guards` runs the curated list of the CI job `guards` (close to a thousand
files, browser specs with Chrome included; up to an hour in one process).
`script/guards --jobs 4` runs it in four processes side by side, each with a test
database of its own (the configured one, then the same name with `_2` to `_4`,
created when missing). `script/guards --list` prints the list, paths on the
command line run instead of it (`script/guards --jobs 4 spec/requests`), and
further arguments go to rspec (`script/guards --fail-fast`).

The **full suite** (`bundle exec rspec` alone) still carries known failures
that CI does not run. A red example there that your change does not touch is
not yours to fix. A new spec for permissions, tenant boundaries or a fixed
vulnerability carries the tag `:ci_guard` and a line in
`.github/workflows/guards.yml` (CLAUDE.md, "CI").

## License

Lalabase is released under the
[GNU Affero General Public License v3.0](LICENSE), version 3 only
(SPDX: `AGPL-3.0-only`). Bundled third-party
components keep their own licenses, listed in
[THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt).

Contributions are also available under the
[Apache License 2.0](LICENSES/Apache-2.0.txt). Their commits end with the line
`License: Apache-2.0`.

The hosted Lalabase Cloud is operated by GBoyke Solutions on this same AGPLv3
codebase plus separately developed components. The open-source edition always
stays fully AGPLv3 and complete on its own.

## Questions?

Ask in the [discussions](https://github.com/lalabase/lalabase/discussions).
Looking for a first task? Issues labelled
[`good first issue`](https://github.com/lalabase/lalabase/labels/good%20first%20issue)
are small and explained.

Thank you for helping build a privacy-first alternative for
DACH teams. 💚
