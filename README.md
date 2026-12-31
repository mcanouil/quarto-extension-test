# Extension Test Extension For Quarto

`extension-test` is an extension for Quarto that tests another Quarto extension against the Quarto CLI, in four layers: it checks the extension's schema and the options its test documents set, runs its Lua unit tests, renders its test documents, and generates more documents from what that schema declares.

A render is not a test. An extension that fails to load writes a warning and still exits 0, so a check that reads the exit code alone reports success.

## Installation

Install it inside a `tests` directory, so it never mixes with the extension under test:

```bash
mkdir -p tests
cd tests && quarto add mcanouil/quarto-extension-test@0.10.0
```

Make `tests` a Quarto project, which is what lets a render resolve the extension under test:

```yaml
# tests/_quarto.yml
project:
  type: extension-test
```

Add `tests` to `.quartoignore`, so `quarto use template` never copies it into a reader's project.

If you are using version control, you will want to check in the `tests` directory.

## Usage

```bash
quarto pandoc lua tests/_extensions/*/extension-test/run.lua
```

It exits non-zero when a case fails, writes TAP to standard output, and writes JSON to `tests/_results/results.json`. Pass `--layer` to run one layer, and `--severity lenient` to report a finding rather than fail on it.

To run the render cases of some test documents only, pass `--filter` with a glob such as `'deck/chrome-*'`.
See [Filter](https://m.canouil.dev/quarto-extension-test/reference.html#filter).

Write your own cases as `tests/*.qmd`, each with a `_quarto.tests` block in its front matter, as q2 `quarto call test` reads it. A directory under `tests/` with its own `_quarto.yml`, such as a book, runs as one case. A repository with none still gets the conformance and smoke layers.

Put Lua unit tests in `tests/unit/*_test.lua`. Each file returns a table of named cases, and the `unit` layer runs each file in a process of its own.

## Continuous integration

Call the reusable workflow. It needs `contents: read` and nothing else.

```yaml
# .github/workflows/test.yml
name: Test

on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]
    paths: ["_extensions/**", "tests/**", ".github/workflows/test.yml"]
  push:
    branches: [main]
    paths: ["_extensions/**", "tests/**", ".github/workflows/test.yml"]

concurrency:
  group: ${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true

permissions:
  contents: read

jobs:
  test:
    if: ${{ github.event.pull_request.draft != true }}
    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@0.11.0
    with:
      quarto-channels: ${{ github.event_name == 'push' && '["release", "minimum"]' || '["release"]' }}
      q2-channels: '["release"]'
```

The `release` channel runs on each pull request and on each push to `main`.
The `minimum` channel installs the version that `quarto-required` names, and runs on a push to `main` only.
When `quarto-required` is above the current release of Quarto, write `pre-release` in place of `release`.
When the minimum is the version of that channel, leave `minimum` out, because it installs the same build twice.

The `minimum` channel reads the `quarto-required` of each `_extensions/<name>/_extension.yml` at the root of the repository, and installs the highest one.
It needs three parts, such as `>=1.9.38`, and the action fails for another form or a missing key.
The runner needs Quarto 1.6.39 or newer.
The channel takes effect from version 0.11.0.

Write the tag of the runner in `tests/_extensions/` after `@`, and not `@main`.
The conformance layer warns when the two differ.

Pass `quarto-channels` to test more than one channel, for example `'["release", "pre-release"]'`.

If a `check` command needs Node.js or a browser, set `node-version` and `playwright-browsers`.
The workflow then installs both before the tests run.
Both inputs take effect from version 0.2.0.
Before that release, the workflow ignores them.

```yaml
    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@0.11.0
    with:
      node-version: "22"
      playwright-browsers: "chromium"
```

If a render or a `check` command needs other tools, set `apt-packages` and `quarto-tools`.
The workflow installs the apt packages before Quarto, and runs `quarto install` for each tool after it.
Both inputs take effect from version 0.3.0.

```yaml
    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@0.11.0
    with:
      apt-packages: "poppler-utils"
      quarto-tools: "verapdf"
```

If the tests take too long in one job, set `shards` to share the test documents between parallel jobs, from 1 to 8.
Each job sets up Quarto again, so the total runner time goes up a little.
The input takes effect from version 0.8.0, and it needs the same version of the extension in `tests/_extensions/`.
See [Shards](https://m.canouil.dev/quarto-extension-test/reference.html#shards).

```yaml
    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@0.11.0
    with:
      shards: 4
```

To run the test documents on q2 as well, set `q2-channels`.
Only the documents that q2 can judge go to q2.
The input takes effect from version 0.2.0.
Before that release, setting it fails the `test-q2` job.
See [Running on q2](https://m.canouil.dev/quarto-extension-test/reference.html#running-on-q2).

```yaml
    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@0.11.0
    with:
      q2-channels: '["release", "nightly"]'
```

To have a failing run open or update one issue in your repository, add a second job and grant it `issues: write` there:

```yaml
  issue:
    needs: test
    if: ${{ failure() }}
    permissions:
      contents: read
      issues: write
    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test-issue.yml@0.11.0
```

The permission is granted on that job alone. A repository that does not want the issue omits the job and grants nothing.

## Shared check helpers

A check hook is the script that a test document runs with `check:`.
The extension ships shell functions for such scripts in `checks/`, so each repository does not keep its own copy.
Source `checks/lib.sh` from a hook in your `tests/_checks/` directory, after `set -euo pipefail`, and replace `<owner>` with the name of your folder in `tests/_extensions/`:

```bash
source "$(dirname "${BASH_SOURCE[0]}")/../_extensions/<owner>/extension-test/checks/lib.sh"

[ "${format}" = html ] || skip_format my-hook.sh
expect "html-title" "a title in the page" has "${output}" "<title>"
tap_done
```

`lib.sh` sets `format` (`html`, `revealjs`, or `typst`) and `output`, the path of the rendered file.
It gives these functions:

- TAP results: `tap_ok`, `tap_not_ok`, `expect`, `tap_done`, and `skip_format`.
- Files and tools: `need`, `has`, and `lacks`.
- PDF: `pdf_text`, `pdf_alt_texts`, `find_verapdf`, and `verapdf_ua1`.
- Browser and accessibility: `find_browser`, `axe_scan`, `axe_clean`, and `probe_slides`.

`checks/axe.sh` is a complete hook that runs axe-core on an HTML output:

```yaml
check: bash _extensions/<owner>/extension-test/checks/axe.sh
```

`probe_slides <deck.html> <probe.js> [slide id ...]` opens a copy of a Reveal.js deck in a headless browser and prints what your probe script writes.
The probe reads the slide ids from `window.DECK_PROBE_SLIDES`, and writes its result in `<pre id="deck-probe">`.
Run `find_browser` first.
This function needs `node` and a Chromium-based browser.

## Documentation

The full documentation lives at <https://m.canouil.dev/quarto-extension-test/>: the `_quarto.tests` front matter, what each layer checks, and the result format.

## Licence

[MIT](https://github.com/mcanouil/quarto-extension-test?tab=MIT-1-ov-file#readme).
