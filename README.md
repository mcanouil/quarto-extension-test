# Extension Test Extension For Quarto

`extension-test` is an extension for Quarto that tests another Quarto extension against the Quarto CLI, in four layers: it checks the extension's schema and the options its test documents set, runs its Lua unit tests, renders its test documents, and generates more documents from what that schema declares.

A render is not a test. An extension that fails to load writes a warning and still exits 0, so a check that reads the exit code alone reports success.

## Installation

Install it inside a `tests` directory, so it never mixes with the extension under test:

```bash
mkdir -p tests
cd tests && quarto add mcanouil/quarto-extension-test@0.7.1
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

Write your own cases as `tests/*.qmd`, each with a `_quarto.tests` block in its front matter, as q2 `quarto call test` reads it. A directory under `tests/` with its own `_quarto.yml`, such as a book, runs as one case. A repository with none still gets the conformance and smoke layers.

Put Lua unit tests in `tests/unit/*_test.lua`. Each file returns a table of named cases, and the `unit` layer runs each file in a process of its own.

## Continuous integration

Call the reusable workflow. It needs `contents: read` and nothing else.

```yaml
# .github/workflows/test.yml
permissions:
  contents: read

jobs:
  test:
    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@main
```

Pass `quarto-channels` to test more than one channel, for example `'["release", "pre-release"]'`.

If a `check` command needs Node.js or a browser, set `node-version` and `playwright-browsers`.
The workflow then installs both before the tests run.
Both inputs take effect from version 0.2.0.
Before that release, the workflow ignores them.

```yaml
    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@main
    with:
      node-version: "22"
      playwright-browsers: "chromium"
```

If a render or a `check` command needs other tools, set `apt-packages` and `quarto-tools`.
The workflow installs the apt packages before Quarto, and runs `quarto install` for each tool after it.
Both inputs take effect from version 0.3.0.

```yaml
    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@main
    with:
      apt-packages: "poppler-utils"
      quarto-tools: "verapdf"
```

If the tests take too long in one job, set `shards` to share the test documents between parallel jobs, from 1 to 8.
Each job sets up Quarto again, so the total runner time goes up a little.
The input takes effect from version 0.8.0, and it needs the same version of the extension in `tests/_extensions/`.
See [Shards](https://m.canouil.dev/quarto-extension-test/reference.html#shards).

```yaml
    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@main
    with:
      shards: 4
```

To run the test documents on q2 as well, set `q2-channels`.
Only the documents that q2 can judge go to q2.
The input takes effect from version 0.2.0.
Before that release, setting it fails the `test-q2` job.
See [Running on q2](https://m.canouil.dev/quarto-extension-test/reference.html#running-on-q2).

```yaml
    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@main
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
    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test-issue.yml@main
```

The permission is granted on that job alone. A repository that does not want the issue omits the job and grants nothing.

## Documentation

The full documentation lives at <https://m.canouil.dev/quarto-extension-test/>: the `_quarto.tests` front matter, what each layer checks, and the result format.

## Licence

[MIT](https://github.com/mcanouil/quarto-extension-test?tab=MIT-1-ov-file#readme).
