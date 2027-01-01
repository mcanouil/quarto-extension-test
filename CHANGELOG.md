# Changelog

## Unreleased

## 0.11.1 (2027-01-01)

- fix: Render Typst documents in the q2 job. Each one failed before, because q2 found no typst. (#81)

## 0.11.0 (2027-01-01)

- feat: Test the minimum Quarto version of an extension with the `minimum` channel, which installs the version that `quarto-required` names. (#75)
- feat: Warn when a workflow uses this repository at a reference that is not the tag of the installed runner. (#75)
- feat: Mark a test document that fails on q2 with `run.extension-test.q2`, so that it cannot fail the q2 job and gives a notice when it passes. (#76)
- feat: Fail conformance when no test document sets an item of `_schema.yml` to a value other than its default. The new case is `conformance/coverage/<extension>`, and `coverage.exempt` in `tests/_quarto.yml` lists the exceptions, each with a reason. (#77)
- fix: Raise the minimum Quarto version of the extension to 1.6.39. (#75)
- fix: Leave a test document that q2 cannot judge, such as one with `noErrors` only, out of the q2 run. (#76)
- fix: Read a list that starts on the dash line of its parent, such as `- - 'first'`, in test documents and schema files, so that the options such a document tests count as covered. (#79)
- fix: Check patterns that were skipped before, such as `a{2}`, `(ab)?` and `\b`, and match `.`, `\w` and `[^a]` against whole characters, as JavaScript does. (#79)
- fix: Fail `conformance/schema` when `_schema.yml` repeats a key. Only `conformance/yaml-strict` reported it before. (#79)

## 0.10.0 (2026-12-31)

- feat: Run the render cases of chosen documents with `--filter`.

## 0.9.0 (2026-12-23)

- feat: Ship shared helpers for check hooks in `checks/`, with TAP results, PDF and accessibility checks, a ready `axe.sh` hook, and a slide probe for Reveal.js decks.

## 0.8.0 (2026-12-23)

- feat: Split the test documents across parallel jobs with `shards` in the reusable workflow, `shard` in the action, and `--shard` in the runner. The default is one job, as before.

## 0.7.1 (2026-12-05)

- fix: Do not scan binary outputs, such as PDF, for shortcode text. Their compressed bytes can match by chance, which failed a Typst case whose document had no shortcode.

## 0.7.0 (2026-12-04)

- feat: Run the Lua unit tests in `tests/unit/*_test.lua` as a new `unit` layer, one process per file, with one case per test. Pick it with `--layer unit`.
- feat: Check in the conformance layer that `_extension.yml` and `_schema.yml` load with a strict YAML reader, and that the test documents set only the options and class attributes that `_schema.yml` declares.

## 0.6.0 (2026-11-16)

- fix: Read a bare `yes` or `no` in `_schema.yml` as a string, as Pandoc does. A boolean default written that way now fails conformance. (#56)
- fix: Fail conformance when `required`, `uniqueItems` or `enumCaseInsensitive` in `_schema.yml` is neither `true` nor `false`, or when `additionalProperties` is neither of these nor a descriptor. The fault is reported at its path in every section, and the default, example or `const` beside it is no longer blamed. (#56)

## 0.5.0 (2026-11-16)

- fix: Fail a `noErrorsOrWarnings` render on a Typst compile warning, such as an unknown font family. The runner read the lower-case `warning:` line as plain output. (#52)
- fix: Read only the standard output of `quarto inspect`. With debug logging on in GitHub Actions, every render case failed with "quarto inspect returned no formats". (#53)
- fix: Refuse a `_schema.yml` with a quote inside a quoted string that is neither escaped nor doubled, as Pandoc does. (#54)
- fix: Refuse the strings `yes` and `no` for a boolean option in a document, an attribute or a shortcode argument, as Pandoc does. (#54)
- fix: Report a key that an object with `additionalProperties: false` does not declare as a warning, not an error. Conformance shows it as an advisory on the default, example or `const` that holds it. (#54)
- feat: Check the descriptors under `cells` in `_schema.yml` like every other descriptor. (#54)

## 0.4.1 (2026-11-16)

- fix: Pass the workflow token as `GH_TOKEN` to `quarto tools`. On Quarto 1.12, the tools step failed with a 403 from the GitHub API and stopped the job. (#50)

## 0.4.0 (2026-11-12)

- feat: Run a Quarto project under `tests/`, such as a book, as one case. The runner stages the extension inside the project, renders it once for each format, and finds the output from the render log. (#48)

## 0.3.0 (2026-11-12)

- feat: Install apt packages and Quarto tools before the tests, with `apt-packages` and `quarto-tools` in the reusable workflow and the action. (#44)
- feat: Require a `shouldError` render to exit with an error code and to write no output file, with `errors: strict` under `run.extension-test`. (#45)

## 0.2.1 (2026-11-08)

- fix: Refuse an output directory or file name that climbs out of the directory it is placed under. The render clears nothing there and fails the case with `outside-tests`. (#40)
- fix: Run the actions from the same commit as the reusable workflow a consumer calls. They had stayed at `0.1.2` whatever ref the workflow was called at. (#39)
- fix: Accept `tag-prefix` on a source in `_dependencies.yml`. The vendored check no longer warns about it as an unknown key. (#42)

## 0.2.0 (2026-10-18)

- feat: Read test cases from the `_quarto.tests` block that q2 uses, in place of the `test:` block, which is removed.
- feat: Fail the render of a test document on a logged warning by default. Use `noErrors` to allow warnings. Generated smoke documents and the demo `example.qmd` still allow warnings.
- feat: Check the content of an output with `ensureFileRegexMatches`, `ensureTypstFileRegexMatches`, `ensureDocxRegexMatches`, `printsMessage`, and `fileExists`.
- feat: Check how many times a message appears with `count` in `printsMessage`, and reject warnings a document does not expect with `warnings: exhaustive`.
- feat: Run a check command of your own after the assertions of each format pass, with `check` under `run.extension-test`. The reusable workflow can set up Node.js and Playwright for it with `node-version` and `playwright-browsers`.
- feat: Run the test documents on q2 as well, with `q2-channels` in the reusable workflow. The runner gains `--stage` and `--unstage`, and leaves out the documents whose verdict q2 cannot share.
- feat: Keep the console output of a render that fails with no diagnostic output, and name it as `output` in the case failure. (#33)
- fix: Report a `printsMessage` count that is too large to be a whole number, such as `1e308`, as an invalid assertion. The render no longer crashes on it.
- fix: Fail a check that prints `Bail out!`, read `# SKIP:` and `# TODO:` with a colon as directives, and reject a `check` that holds only whitespace. Timeout messages now print whole seconds, such as `6` in place of `6.0`. (#26)
- fix: Reject a `timeout` over `86400` seconds as an invalid option. A huge value such as `1e308` no longer stops the render layer. (#27)
- fix: Fail a `fileExists` entry that names a directory, as q2 does. (#29)
- fix: Kill a render or check command that ignores SIGTERM, 10 seconds after its timeout. (#30)
- fix: Read a warning whose `(W)` marker and text reach the render log in separate records as one warning. A document that warns no longer passes the default rule by chance. (#34)

## 0.1.2 (2026-09-23)

### Bug Fixes

- fix: Remove the placeholder extension schema, which offered an `example-option` that the extension never read. (#14)

### Documentation

- docs: Document the `test:` front matter, the runner options, each layer, and the result format on the website. (#14)

## 0.1.1 (2026-09-23)

### Refactoring

- build: Fetch the schema validator from a Quarto Wizard release asset rather than a raw path inside its repository, which a refactor could move without notice. The vendored file is unchanged. (#11)

## 0.1.0 (2026-09-06)

### New Features

- feat: Initial release.
