--- Extension Test - Layer B, render.
---
--- Renders each test document to each of its formats and inspects what the
--- render leaves behind. Exit code alone is not enough: an extension that
--- fails to load logs a warning and still exits 0, which is precisely the
--- breakage a Quarto update causes. The `_quarto.tests` block of a document
--- chooses the formats, the log rule, and the assertions.

local util = require('util')
local stage = require('stage')
local shard = require('shard')
local frontmatter = require('frontmatter')
local cli = require('cli')
local log = require('log')
local assertions = require('assert')
local check = require('check')
local pool = require('pool')
local vocabulary = require('vocabulary')

local M = {}

--- Warnings that fail a case despite Quarto exiting 0.
---
--- Measured: an extension that is not resolved produces
--- `WARNING ... Shortcode 'probe' not found` and `Output created`, exit 0.
--- These fail a case under every policy, including `noErrors`, where other
--- warnings are allowed, because they mean the extension never ran.
M.PROMOTED_WARNINGS = {
  { pattern = "Shortcode '[^']*' not found", reason = 'shortcode-not-found' },
  { pattern = 'Extension [^%s]* not found', reason = 'extension-not-found' },
  { pattern = "filter '[^']*' not found", reason = 'filter-not-found' },
}

--- Markers left in output when a shortcode did not expand.
---
--- HTML escapes the delimiters; Typst, LaTeX and markdown do not. Both forms
--- are checked because the same failure looks different per format.
M.UNEXPANDED_MARKERS = { '{{<', '{{&lt;' }

--- Output suffixes whose files are compressed or zipped, not plain text.
local BINARY_SUFFIXES = { pdf = true, docx = true, pptx = true, epub = true, odt = true }

--- Documents that are never test inputs.
local function is_ignored(relative)
  return relative:match('^_')
    or relative:match('/_')
    or relative:match('^_extensions/')
    or relative:match('^generated/')
    or relative:match('^_results/')
    or relative:match('^_output/')
    or relative:match('^%.quarto/')
    or relative:match('^node_modules/')
    or relative:match('/node_modules/')
end

--- Collect `.qmd` documents and project directories under a directory,
--- relative to it.
---
--- A directory below the base that holds its own project file is one entry,
--- and its documents are not collected. Each of them renders the whole
--- project, so a book would otherwise render once for each chapter.
--- @param base string
--- @param prefix string|nil
--- @param found table[]|nil
--- @return table[] entries {relative, project}
local function collect(base, prefix, found)
  prefix = prefix or ''
  found = found or {}
  for _, name in ipairs(util.list_dir(base)) do
    local relative = prefix == '' and name or (prefix .. '/' .. name)
    local absolute = util.join(base, name)
    if util.is_dir(absolute) then
      if not is_ignored(relative .. '/') then
        if stage.missing_project(absolute) then
          collect(absolute, relative, found)
        else
          found[#found + 1] = { relative = relative, project = true }
        end
      end
    elseif name:match('%.qmd$') and not is_ignored(relative) then
      found[#found + 1] = { relative = relative, project = false }
    end
  end
  return found
end

--- Decide what to render.
---
--- A repository with no authored test document still gets a working layer
--- from its own demo file, so `--init` alone is enough to be testing
--- something. `docs/` is never a candidate: it documents the extension rather
--- than exercising it, and it often stages the extension with a script this
--- runner knows nothing about.
--- @param root string
--- @param tests string
--- @return table[] documents {relative, absolute, origin, project, default_policy, ignores_exhaustive}
function M.discover(root, tests)
  local documents = {}
  for _, entry in ipairs(collect(tests)) do
    documents[#documents + 1] = {
      relative = entry.relative,
      absolute = util.join(tests, entry.relative),
      origin = 'tests',
      project = entry.project,
    }
  end
  if #documents > 0 then
    return documents
  end

  for _, name in ipairs({ 'example.qmd', 'template.qmd' }) do
    local absolute = util.join(root, name)
    if util.exists(absolute) then
      -- The demo documents the extension rather than testing it, so, as for
      -- a generated document, warnings are allowed and `exhaustive` does not
      -- apply.
      return { {
        relative = name, absolute = absolute, origin = 'demo',
        default_policy = 'noErrors', ignores_exhaustive = true,
      } }
    end
  end
  return {}
end

--- Keep the documents whose tests-relative path matches a glob.
--- A leading `tests/` and a trailing `.qmd` are optional on both sides.
--- @param documents table[] from `M.discover`
--- @param glob string `*` matches any run of characters and `?` matches one
--- @return table[] documents, in the given order
function M.filter(documents, glob)
  local bare = glob:gsub('^tests/', ''):gsub('%.qmd$', '')
  local pattern = '^' .. bare:gsub('%W', function(character)
    if character == '*' then
      return '.*'
    end
    return character == '?' and '.' or ('%' .. character)
  end) .. '$'
  local kept = {}
  for _, document in ipairs(documents) do
    if document.relative:gsub('%.qmd$', ''):match(pattern) then
      kept[#kept + 1] = document
    end
  end
  return kept
end

--- The absolute directories of the project cases among the documents.
--- @param documents table[] from `M.discover`
--- @return string[]
function M.project_dirs(documents)
  local dirs = {}
  for _, document in ipairs(documents) do
    if document.project then
      dirs[#dirs + 1] = document.absolute
    end
  end
  return dirs
end

--- The document of a project that carries its `_quarto.tests` block.
---
--- Quarto merges the project file into each document, so inspecting this one
--- reads the block of `_quarto.yml` together with its own front matter. A
--- book and a website start at `index.qmd`. Without one, the first input that
--- `quarto inspect` lists is used.
--- @param dir string project directory
--- @return string|nil path absolute path
--- @return string|nil error
function M.project_main(dir)
  local index = util.join(dir, 'index.qmd')
  if util.exists(index) then
    return index, nil
  end
  local inputs, err = cli.project_inputs(dir)
  if not inputs then
    return nil, err
  end
  if pandoc.path.is_absolute(inputs[1]) then
    return nil, 'quarto inspect lists `' .. inputs[1] .. '` outside the project directory it reports'
  end
  return util.join(dir, inputs[1]), nil
end

--- Why `q2 call test` cannot judge a document, or nil when it can.
--- @param options table
--- @param document table from `M.discover`
--- @param descriptors table `run.extension-test` descriptors
--- @return string|nil reason
local function q2_reason(options, document, descriptors)
  if document.origin == 'demo' then
    return 'the demo document is outside the tests project'
  end
  if document.project then
    return 'a project renders as a whole, and q2 tests one document at a time'
  end
  local info, inspect_err = cli.inspect(document.absolute, options.tests)
  if not info then
    return inspect_err
  end
  local spec, problem = frontmatter.spec(info.tests)
  if problem then
    return 'front-matter-invalid: ' .. problem
  end
  local stem = pandoc.path.filename(document.relative):gsub('%.qmd$', '')
  local settings, options_err = frontmatter.options(spec.run, descriptors, stem)
  if options_err then
    return '`run.extension-test` does not validate: ' .. options_err
  end
  return vocabulary.q2_selection(spec, settings).reason
end

--- Decide which discovered documents `q2 call test` can judge.
---
--- The front matter is read as `M.execute` reads it, from the staged project,
--- but nothing is rendered. `run.skip` is not a reason here, because q2 reads
--- `run` itself.
--- @param options table
--- @param descriptors table `run.extension-test` descriptors
--- @return table[] records {relative, absolute, included, reason}, in discovery order
function M.q2_documents(options, descriptors)
  local records = {}
  for _, document in ipairs(M.discover(options.root, options.tests)) do
    local reason = q2_reason(options, document, descriptors)
    records[#records + 1] = {
      relative = document.relative,
      absolute = document.absolute,
      included = reason == nil,
      reason = reason,
    }
  end
  return records
end

--- The first promoted warning among the log lines.
--- @param lines table[] from `log.read`
--- @return table|nil {reason, message}
function M.promoted(lines)
  for _, line in ipairs(lines) do
    if line.level == 'WARN' then
      for _, rule in ipairs(M.PROMOTED_WARNINGS) do
        if line.message:match(rule.pattern) then
          return { reason = rule.reason, message = line.message }
        end
      end
    end
  end
  return nil
end

--- Why the log fails the rule of a format, if it does.
---
--- Only what Quarto logged is judged. A note the runner adds to the case,
--- such as the one for an incomplete log record, is never passed in here.
--- @param policy string `noErrorsOrWarnings` or `noErrors`
--- @param errors string[] messages of the log lines at ERROR
--- @param warnings string[] messages of the log lines at WARN
--- @return string|nil reason
--- @return string|nil message
function M.log_failure(policy, errors, warnings)
  if #errors > 0 then
    return 'error-logged', errors[1]
  end
  if policy == 'noErrorsOrWarnings' and #warnings > 0 then
    return 'warning-logged', warnings[1]
  end
  return nil, nil
end

--- Where quarto-cli writes a kept `.typ` file: beside the input, named after
--- it, also when `output-file` or `output-dir` is set (measured). A book
--- keeps one file, named after its main document (measured).
--- @param input string absolute path of the document, or of the main document of a project
--- @return string
function M.kept_typ_path(input)
  return (pandoc.path.split_extension(input)) .. '.typ'
end

--- Where the render of a project put its output.
---
--- `quarto inspect` reports no output name for a project, so the path comes
--- from the `Output created` line of the render log, relative to the project
--- directory. Only a path the render reports is read, so an older output left
--- in the project directory is never taken for this one.
--- @param document table a project case from `M.discover`
--- @param lines table[] from `log.read`
--- @return string|nil path
--- @return string|nil reason `outside-project` when the path climbs out of the project, `output-not-found` otherwise
function M.project_output(document, lines)
  local reported = log.output_created(lines)
  if not reported then
    return nil, 'output-not-found'
  end
  local path = reported
  if not pandoc.path.is_absolute(path) then
    path = util.join(document.absolute, path)
  end
  if not util.is_within(document.absolute, path) then
    return nil, 'outside-project'
  end
  if not util.exists(path) then
    return nil, 'output-not-found'
  end
  return path, nil
end

--- The message of a failed render that left no error to quote.
M.NO_DIAGNOSTIC = 'the render failed with no diagnostic output'

--- The most informative line of a failed render.
---
--- Quarto reports a Lua failure as a message followed by a stack trace, and
--- the trace is the least useful part. The frame naming a file inside the
--- extension under test is the most useful, because it points at the line the
--- author has to change, so it is preferred when present.
--- @param output string combined command output
--- @param errors string[] error lines already scanned from the log
--- @return string
function M.first_error(output, errors)
  if #errors > 0 then
    return errors[1]
  end
  local headline, frame
  for _, line in ipairs(util.lines(output)) do
    local trimmed = util.trim(line)
    if trimmed ~= '' and not headline
      and (trimmed:match('^[Ee]rror') or trimmed:match('^ERROR')) then
      headline = trimmed
    end
    if not frame and trimmed:match('_extensions/') and trimmed:match(':%d+:') then
      frame = trimmed
    end
  end
  if headline and frame then
    return headline .. ' (' .. frame .. ')'
  end
  return headline or frame or M.NO_DIAGNOSTIC
end

--- Remove the regions of an output that quote code.
---
--- An extension documents itself by showing its own shortcode syntax, in a
--- fenced block or an inline span. Both reach the output as literal text that
--- looks exactly like a shortcode which failed to expand, so they are removed
--- before the scan. Quarto's `{{{< … >}}}` escape is not handled: it renders
--- to a literal `{{<` wherever it is written, and the same text in running
--- prose is indistinguishable from the failure this scan exists to find.
--- @param text string
--- @return string
local function without_code(text)
  -- HTML first, because a rendered code block is `<pre>` or `<code>` by then
  -- and the fence characters are long gone.
  text = text:gsub('<pre.-</pre>', ' ')
  text = text:gsub('<code.-</code>', ' ')
  -- Markdown and Typst outputs keep their fences and spans. Both are matched
  -- on a run of backticks closed by a run of the same length, because Pandoc
  -- widens the run when the quoted content holds backticks of its own, and a
  -- pattern fixed at three strips half of a wider one. Under-stripping here
  -- fails a case rather than missing one, so it is worth the care.
  -- The leading newline lets the pattern match a fence that opens the file.
  text = ('\n' .. text):gsub('\n(```+)[^\n]*\n.-\n%1', '\n')
  text = text:gsub('(`+)[^\n]-%1', ' ')
  return text
end

--- Whether an output file still holds unexpanded shortcode text.
---
--- A heuristic, and the secondary net: Quarto reports an unresolved shortcode
--- as a warning, which `PROMOTED_WARNINGS` fails on directly. A miss here
--- therefore costs a check rather than the whole layer.
---
--- Binary outputs are not scanned: their compressed bytes can spell a marker
--- by chance, and a shortcode in them is not readable text anyway.
--- @param path string
--- @return boolean
function M.has_unexpanded(path)
  local suffix = (path:match('%.(%w+)$') or ''):lower()
  if BINARY_SUFFIXES[suffix] then
    return false
  end
  local text = util.read_file(path)
  if not text then
    return false
  end
  text = without_code(text)
  for _, marker in ipairs(M.UNEXPANDED_MARKERS) do
    if text:find(marker, 1, true) then
      return true
    end
  end
  return false
end

--- Fix all that one case needs, before anything is rendered.
---
--- The plan copies `context`, because `M.execute` reuses that table for the
--- next document. It reads nothing that a render can change: `prepare` does.
--- @param context table {tests, log_dir, settings, exhaustive, check, document, inspected, layer, output_files, output_dir, fallback_output_file, support_dir, run_warnings}
--- @param target table a format entry from `frontmatter.spec`
--- @param round integer|nil position of the format in its document
--- @return table planned the fields of `context`, plus {target, format, round, id, log_path, console_path, check_log_path, output_file, outputs, output_is_typ, is_typst, keeps_typ}
local function plan(context, target, round)
  context.sequence = (context.sequence or 0) + 1
  local planned = {}
  for key, value in pairs(context) do
    planned[key] = value
  end

  local document, format = context.document, target.name
  planned.target = target
  planned.format = format
  planned.round = round or 1
  planned.layer = context.layer or 'render'
  planned.id = string.format('%s/%s/%s', planned.layer, document.relative:gsub('%.qmd$', ''), format)
  -- The slug is lossy, so `a/b/html` and `a-b/html` would share a file.
  -- The sequence keeps every case's log distinct.
  local slug = string.format('%03d-%s', context.sequence, planned.id:gsub('[^%w]+', '-'))
  planned.log_path = util.join(context.log_dir, slug .. '.log')
  planned.console_path = util.join(context.log_dir, slug .. '.output.log')
  planned.check_log_path = util.join(context.log_dir, slug .. '.check.log')

  local output_file = context.output_files[format] or context.fallback_output_file
  local base = format:match('([^%-]+)$') or format
  planned.output_file = output_file
  -- A project writes inside its own directory, so it shares no output with
  -- another case.
  planned.outputs = not document.project
    and M.output_candidates(context.tests, document, format, output_file, context.output_dir) or {}
  planned.output_is_typ = type(output_file) == 'string' and output_file:match('%.typ$') ~= nil
  planned.is_typst = base == 'typst' or planned.output_is_typ
  planned.keeps_typ = base == 'typst' and not planned.output_is_typ
  return planned
end

--- Clear what an earlier render left, and give the command of this one.
---
--- Runs just before the render, and again before each new render of the same
--- plan. Sets `typ_path` and `typ_preexisting` on the plan.
--- @param planned table from `plan`
--- @return string|nil command nil when the output path is refused
--- @return table|nil case the failed case, when the output path is refused
local function prepare(planned)
  local document, format = planned.document, planned.format
  os.remove(planned.log_path)
  os.remove(planned.console_path)

  -- A previous format wrote into the same directory, so the render clears
  -- what it left before this one starts. A project needs no clearing, because
  -- its output is the path its own render log reports.
  local cleared, refused = true, nil
  if not document.project then
    cleared, refused = M.clear_stale_output(planned.tests, document, format, planned.output_file,
      planned.output_dir)
  end
  if not cleared then
    -- Nothing has been rendered, so there is no log to read or to point at:
    -- the case is built here rather than from the render's diagnostics.
    local status, failure = M.grade_missing(refused, format, nil)
    return nil, {
      id = planned.id,
      layer = planned.layer,
      status = status,
      target = { kind = document.origin, document = document.relative, format = format },
      diagnostics = { errors = {}, warnings = {} },
      assertions = {},
      failure = failure,
    }
  end

  -- A `.typ` file that is already there is not the render's to remove: it
  -- may be hand-written. Only one the render kept is removed, after grading.
  -- The first answer holds for a second render, which would otherwise take
  -- the file the first one kept for a hand-written one.
  planned.typ_path = M.kept_typ_path(planned.inspected)
  if planned.keeps_typ then
    if planned.typ_preexisting == nil then
      planned.typ_preexisting = util.exists(planned.typ_path)
    elseif not planned.typ_preexisting then
      os.remove(planned.typ_path)
    end
  end

  -- A project renders from its own directory, which is where Quarto finds
  -- its project file and where the log paths start.
  local cwd = document.project and document.absolute or planned.tests
  return cli.render_command(cwd, document.absolute, format, planned.log_path, planned.settings.timeout)
end

--- Judge a finished render.
---
--- The checks run in a fixed order, and the first one that fails gives the
--- reason of the case. Under `shouldError`, only the timeout check, the
--- `shouldError` check, and the `printsMessage` entries apply. With
--- `errors: strict`, the `shouldError` check also needs a non-zero exit and
--- no output file.
--- @param planned table from `plan`, after `prepare`
--- @param result table {code, output, elapsed} of the render command
--- @return table case
local function judge(planned, result)
  local document, settings, target = planned.document, planned.settings, planned.target
  local format, id, log_path = planned.format, planned.id, planned.log_path
  local code, elapsed = result.code, result.elapsed
  local lines, incomplete, log_missing = log.read(log_path)
  local errors, logged_warnings = log.messages_at(lines, 'ERROR'), log.messages_at(lines, 'WARN')
  -- The diagnostics hold the logged warnings and the notes of the runner.
  -- The log rule reads `logged_warnings` alone.
  local warnings = table.move(logged_warnings, 1, #logged_warnings, 1, {})
  if incomplete then
    warnings[#warnings + 1] = 'a log record could not be read and was ignored'
  end

  local case = {
    id = id,
    layer = planned.layer,
    target = { kind = document.origin, document = document.relative, format = format },
    diagnostics = { errors = errors, warnings = warnings },
    assertions = {},
  }

  local prefix = planned.tests .. '/'
  local function tests_relative(path)
    return path:sub(1, #prefix) == prefix and path:sub(#prefix + 1) or path
  end

  local function fail(stage_name, reason, message)
    case.status = 'fail'
    case.failure = { stage = stage_name, reason = reason, message = message, log = log_path }
    return case
  end

  local function locate_output()
    if document.project then
      return M.project_output(document, lines)
    end
    return M.output_path(planned.tests, document, format, planned.output_file, planned.output_dir)
  end

  local function grade_assertions(ctx, log_only)
    local entries, notes = assertions.evaluate(target.assertions, ctx, log_only)
    case.assertions = entries
    for _, note in ipairs(notes) do
      warnings[#warnings + 1] = note
    end
    -- The summary and the TAP read the case warnings, so an assertion that
    -- did not run, or that q2 rejects, is named there too.
    for _, entry in ipairs(entries) do
      if entry.status == 'skip' then
        warnings[#warnings + 1] = string.format('%s did not run: %s', entry.id, tostring(entry.message))
      end
      for _, warning in ipairs(entry.warnings or {}) do
        if not util.contains(warnings, warning) then
          warnings[#warnings + 1] = warning
        end
      end
    end
    local message = assertions.failure(entries)
    if message then
      return fail('assert', 'assertion-failed', message)
    end
    case.status = 'pass'
    return case
  end

  -- A timeout is the harness giving up, not the failure the document
  -- declares, so `shouldError` does not turn a stall into a pass.
  if util.timed_out(code, util.timeout_command() and settings.timeout, elapsed) then
    return fail('render', 'timeout', string.format('the render exceeded %s seconds', tostring(settings.timeout)))
  end

  -- With no log, the log rule cannot be judged, and an empty log would read
  -- as a clean one. That is a gap in this run, so the case is a skip. A
  -- render that exits with an error code is still judged on its exit code,
  -- and so is a strict `shouldError` render, which fails on exit 0 alone.
  local strict = target.policy == 'shouldError' and settings.errors == 'strict'
  if log_missing and code == 0 and not strict then
    case.status = 'skip'
    case.failure = {
      stage = 'log', reason = 'log-missing',
      message = 'Quarto wrote no log to ' .. log_path .. ', so the log rule cannot be checked',
    }
    return case
  end

  if target.policy == 'shouldError' then
    if strict then
      if code == 0 then
        return fail('render', 'exit-zero',
          'the case declares `shouldError` with `errors: strict` but the render exited 0')
      end
      local written, missing = locate_output()
      if written then
        return fail('assert', 'output-written', string.format(
          'the case declares `shouldError` with `errors: strict` but the render wrote %s', tests_relative(written)))
      end
      -- With no file to look for, the absence of the output cannot be checked.
      if missing == 'unknown-suffix' then
        case.status, case.failure = M.grade_missing(missing, format, log_path)
        return case
      end
    elseif code == 0 and #errors == 0 then
      return fail('log', 'unexpected-pass',
        'the case declares `shouldError` but the render exited 0 and logged no error')
    end
    return grade_assertions({ lines = lines }, true)
  end

  if code ~= 0 then
    local message = M.first_error(result.output, errors)
    fail('render', 'exit ' .. tostring(code), message)
    -- With nothing to quote, the console output is all there is to go on,
    -- so it is kept beside the log rather than lost with the run.
    if message == M.NO_DIAGNOSTIC then
      local written, err = util.write_file(planned.console_path, result.output)
      if written then
        case.failure.output = planned.console_path
      else
        warnings[#warnings + 1] = 'the console output could not be kept: ' .. tostring(err)
      end
    end
    return case
  end


  -- The render succeeded. Everything below is the difference between
  -- "Quarto exited 0" and "the extension actually did something".
  local promoted = M.promoted(lines)
  if promoted then
    return fail('assert', promoted.reason, promoted.message)
  end

  local log_reason, log_message = M.log_failure(target.policy, errors, logged_warnings)
  if log_reason then
    return fail('log', log_reason, log_message)
  end

  -- Under `exhaustive`, a `noErrors` format allows only the warnings that a
  -- `printsMessage` entry expects.
  if planned.exhaustive and target.policy == 'noErrors' then
    local unexpected, unusable = assertions.unexpected_warnings(target.assertions, logged_warnings)
    if #unexpected > 0 then
      local message = unexpected[1]
      if #unusable > 0 then
        message = string.format('%s (%s)', message, table.concat(unusable, '; '))
      end
      return fail('log', 'unexpected-warning', message)
    end
  end

  local output_path, missing = locate_output()
  if not output_path then
    case.status, case.failure = M.grade_missing(missing, format, log_path)
    return case
  end
  if M.has_unexpanded(output_path) then
    return fail('assert', 'shortcode-not-expanded',
      'the output still holds shortcode text, so the shortcode did not expand')
  end

  local output_label = tests_relative(output_path)
  local ctx = {
    lines = lines,
    output_path = output_path,
    output_label = output_label,
    output_dir = pandoc.path.directory(output_path),
    support_dir = planned.support_dir or (pandoc.path.split_extension(output_path) .. '_files'),
    -- Only a Typst render keeps a `.typ` file, so another format has none to
    -- read, whatever sits beside the document.
    typ_path = planned.is_typst and (planned.output_is_typ and output_path or planned.typ_path) or nil,
    format = format,
    typ_preexisting = planned.typ_preexisting or false,
    typ_label = planned.output_is_typ and output_label or pandoc.path.filename(planned.typ_path),
  }
  grade_assertions(ctx, false)
  if case.status ~= 'pass' or not planned.check then
    return case
  end

  local checked = check.run({
    tests = planned.tests,
    command = planned.check,
    timeout = settings.timeout,
    log_path = planned.check_log_path,
    env = {
      EXTENSION_TEST_INPUT = document.absolute,
      EXTENSION_TEST_OUTPUT = output_path,
      EXTENSION_TEST_FORMAT = format,
      EXTENSION_TEST_CASE_ID = id,
    },
  })
  table.move(checked.entries, 1, #checked.entries, #case.assertions + 1, case.assertions)
  if checked.status == 'timeout' or checked.status == 'fail' then
    fail('check', checked.status == 'timeout' and 'timeout' or 'check-failed', checked.message)
    case.failure.log = checked.log
  end
  return case
end

--- Judge a finished render, and remove the `.typ` file it kept for an
--- assertion, whatever the outcome.
--- @param planned table from `plan`, after `prepare`
--- @param result table {code, output, elapsed} of the render command
--- @return table case
local function grade(planned, result)
  local case = judge(planned, result)
  if planned.keeps_typ and not planned.typ_preexisting then
    os.remove(planned.typ_path)
  end
  return case
end

--- Exposed so the tests can make a batch.
M.plan = plan

--- The formats whose render compiles Sass, and so creates the Sass cache.
local SASS_FORMATS = { html = true, revealjs = true, dashboard = true }

--- Split planned cases into the batches that can render at the same time.
---
--- One job gives one case per batch, in order. With more, the first HTML
--- render runs alone, because renders that create the Sass cache together
--- lock it. A round then holds the same format position of every document, so
--- two formats of one document never render together. A case that can write
--- the same file as an earlier one of its round runs alone after that round,
--- once the earlier output has been read.
--- @param plans table[] from `plan`, in document and format order
--- @param jobs integer
--- @return table[][] batches
function M.batches(plans, jobs)
  local batches = {}
  if jobs == 1 then
    for index, planned in ipairs(plans) do
      batches[index] = { planned }
    end
    return batches
  end

  local warm_up
  for _, planned in ipairs(plans) do
    if SASS_FORMATS[planned.format:match('([^%-]+)$')] then
      warm_up = planned
      batches[1] = { planned }
      break
    end
  end

  local rounds, last = {}, 0
  for _, planned in ipairs(plans) do
    if planned ~= warm_up then
      rounds[planned.round] = rounds[planned.round] or {}
      table.insert(rounds[planned.round], planned)
      last = math.max(last, planned.round)
    end
  end
  for number = 1, last do
    local together, alone, taken = {}, {}, {}
    for _, planned in ipairs(rounds[number] or {}) do
      local clash = false
      for _, path in ipairs(planned.outputs) do
        -- Two names that differ only in case are one file on some systems.
        local key = pandoc.path.normalize(path):lower()
        -- One case can list a path twice, so its own claim is no clash.
        clash = clash or (taken[key] or planned) ~= planned
        taken[key] = taken[key] or planned
      end
      if clash then
        alone[#alone + 1] = { planned }
      else
        together[#together + 1] = planned
      end
    end
    if #together > 0 then
      batches[#batches + 1] = together
    end
    table.move(alone, 1, #alone, #batches + 1, batches)
  end
  return batches
end

--- Whether a render failed because another one held a Quarto cache.
--- @param result table {code, output, elapsed}
--- @return boolean
local function is_locked(result)
  return result.code ~= 0 and result.output:find('database is locked', 1, true) ~= nil
end

--- Render a batch of cases together, then judge them one at a time.
---
--- With more than one job, a render that finds a Quarto cache locked runs
--- again alone, once. Its warning is added after the case is judged, so it
--- cannot fail the case. Each case is also set on its plan as soon as it is
--- judged, so an error in a later one does not lose it.
--- @param batch table[] from `M.batches`
--- @param jobs integer
--- @param run function|nil replaces `pool.run`
--- @return table[] cases, in the order of the batch
function M.run_batch(batch, jobs, run)
  run = run or pool.run
  local commands, rendered = {}, {}
  for _, planned in ipairs(batch) do
    local command, refused = prepare(planned)
    planned.case = refused
    if command then
      commands[#commands + 1] = command
      rendered[#rendered + 1] = planned
    end
  end

  if #rendered > 0 then
    local dir = util.join(rendered[1].log_dir, 'pool')
    local results, ran_again = run(commands, jobs, dir), {}
    if jobs > 1 then
      for index, planned in ipairs(rendered) do
        if is_locked(results[index]) then
          local command = prepare(planned)
          results[index] = run({ command }, 1, dir)[1]
          ran_again[index] = true
        end
      end
    end
    for index, planned in ipairs(rendered) do
      local case = grade(planned, results[index])
      if ran_again[index] then
        table.insert(case.diagnostics.warnings, 'the render ran again, because the Quarto cache was locked')
      end
      planned.case = case
    end
  end

  local cases = {}
  for index, planned in ipairs(batch) do
    cases[index] = planned.case
  end
  return cases
end

--- Render one document to one format and judge the result.
---
--- Exposed so the tests can drive the one place a refused path is judged.
--- @param context table see `plan`
--- @param target table a format entry from `frontmatter.spec`
--- @return table case
function M.render_one(context, target)
  return M.run_batch({ plan(context, target) }, 1)[1]
end

--- Grade a render whose output could not be found.
---
--- An unknown suffix means there is nowhere to look, which is a gap in this
--- harness rather than a fault in the extension, so it stays a skip. Every
--- other reason is a failure: the render claimed success and produced nothing
--- to read, and reporting that as a skip is how a layer comes to assert nothing
--- inside a run that passes.
---
--- Separate from `render_one` so the mapping can be exercised. Nothing reaches
--- it through a fixture: a render that succeeds while writing nothing findable
--- was easy to construct when the harness guessed the output name, and is not
--- now that the name and the directory both come from `quarto inspect`.
---
--- @param missing string The reason `output_path` gave.
--- @param format string The format that was rendered.
--- @param log_path string|nil The render log, when one was written.
--- @return string status `skip` for an unplaceable format, otherwise `fail`.
--- @return table failure The failure record for the case.
function M.grade_missing(missing, format, log_path)
  local unplaceable = missing == 'unknown-suffix'
  local message
  if unplaceable then
    message = string.format('this harness does not know what file a `%s` render writes', format)
  elseif missing == 'outside-tests' then
    message = string.format(
      'the output directory or name reported for `%s` climbs out of the directory it is placed under, so nothing was removed or rendered',
      format)
  elseif missing == 'outside-project' then
    message = string.format('the `%s` output of the project is outside the project directory, so it is not read', format)
  else
    message = string.format('the render reported success but wrote no `%s` output to check', format)
  end
  return unplaceable and 'skip' or 'fail', {
    stage = 'assert',
    reason = missing,
    message = message,
    log = log_path,
  }
end

--- Where a render put its output.
---
--- @param tests string
--- @param document table
--- @param format string
--- @param output_file string|nil the name Quarto reports for this format
--- @param output_dir string|nil the output directory Quarto resolved
--- @return string|nil path
--- @return string|nil reason `unknown-suffix` when there is nowhere to look, `outside-tests` when a path climbs out of its directory, `output-not-found` otherwise
function M.output_path(tests, document, format, output_file, output_dir)
  local candidates, reason = M.output_candidates(tests, document, format, output_file, output_dir)
  if not candidates then
    return nil, reason
  end
  for _, candidate in ipairs(candidates) do
    if util.exists(candidate) then
      return candidate, nil
    end
  end
  return nil, 'output-not-found'
end

--- Every path a render of this document and format could have written.
--- @return string[]|nil candidates
--- @return string|nil reason `unknown-suffix` when there is nowhere to look, `outside-tests` when a path climbs out of its directory
function M.output_candidates(tests, document, format, output_file, output_dir)
  local extensions = {
    html = 'html', revealjs = 'html', typst = 'pdf', pdf = 'pdf',
    docx = 'docx', gfm = 'md', markdown = 'md', commonmark = 'md',
    latex = 'tex', beamer = 'pdf', pptx = 'pptx', epub = 'epub',
  }
  -- A contributed format is `<extension>-<base>`, so the trailing base name
  -- decides the suffix. There is deliberately no fallback: guessing `.html`
  -- finds the previous format's output in the same directory, and scanning
  -- the wrong file gives a false pass or blames the wrong format. A format
  -- this table does not know is still placed when Quarto reports a name
  -- carrying its own extension, because that name needs no guess.
  local base = format:match('([^%-]+)$') or format
  local suffix = extensions[format] or extensions[base]

  -- A document that sets `output-file` writes under that name rather than its
  -- own, and `quarto inspect` reports the name per format. Looking only for a
  -- file named after the document finds nothing in that case, which used to
  -- leave the layer asserting nothing while the run reported a pass. Quarto
  -- reports the name with or without the suffix, so one is added only when it
  -- is missing.
  local name
  if output_file and output_file ~= '' then
    name = output_file
    if suffix then
      if name:sub(-#suffix - 1) ~= '.' .. suffix then
        name = name .. '.' .. suffix
      end
    elseif not name:match('%.[%w]+$') then
      -- No mapped suffix and a reported name with no extension of its own
      -- leaves nothing to look for.
      return nil, 'unknown-suffix'
    end
  elseif suffix then
    name = (document.relative:match('([^/]+)%.qmd$') or 'index') .. '.' .. suffix
  else
    return nil, 'unknown-suffix'
  end

  -- `output-file` renames the file, never the directory it sits in.
  local relative_dir = document.relative:match('^(.*/)[^/]+%.qmd$') or ''
  local absolute_dir = document.absolute:match('^(.*[/\\])[^/\\]+%.qmd$') or ''
  -- The directory and the name come from the target repository's own
  -- configuration, and the render removes whatever is placed here. A path
  -- that climbs out of the directory it was built under is refused, so a
  -- repository cannot steer the removal at files it does not own. The path
  -- beside the document is held to the document's directory, because a demo
  -- document sits at the repository root rather than under the tests.
  local candidates = { { path = absolute_dir .. name, root = absolute_dir } }
  if output_dir then
    candidates[#candidates + 1] = { path = util.join(tests, output_dir, relative_dir .. name), root = tests }
  end
  -- The defaults stay as a fallback, for a document inspected without a
  -- project or a Quarto that reports no directory.
  candidates[#candidates + 1] = { path = util.join(tests, '_output', relative_dir .. name), root = tests }
  candidates[#candidates + 1] = { path = util.join(tests, '_site', relative_dir .. name), root = tests }

  local paths = {}
  for _, candidate in ipairs(candidates) do
    if not util.is_within(candidate.root, candidate.path) then
      return nil, 'outside-tests'
    end
    paths[#paths + 1] = candidate.path
  end
  return paths, nil
end

--- Remove what an earlier render may have left where this one will write.
---
--- Every candidate is removed rather than the first one that exists, because
--- a stale copy left in any of them would let a render that wrote nothing be
--- read as a pass. A format this harness cannot place has nothing to remove.
--- A candidate outside its directory removes nothing at all, and says so.
--- @return boolean|nil cleared true, or nil when a path was refused
--- @return string|nil reason `outside-tests` when a path climbed out
function M.clear_stale_output(tests, document, format, output_file, output_dir)
  local candidates, reason = M.output_candidates(tests, document, format, output_file, output_dir)
  if not candidates then
    if reason == 'outside-tests' then
      return nil, reason
    end
    return true
  end
  for _, path in ipairs(candidates) do
    os.remove(path)
  end
  return true
end

--- The output name to use for a format that `quarto inspect` does not report.
---
--- Quarto writes such a format under the document's top-level `output-file`.
--- A name set inside one format block does not apply to the others. Without
--- a top-level name, nil leaves `output_candidates` to add the suffix of the
--- format to the stem, or to report a format it cannot place.
--- @param path string absolute path of the document
--- @return string|nil
function M.fallback_output_file(path)
  local declared = frontmatter.document_output_file(path)
  if declared then
    return (pandoc.path.split_extension(declared))
  end
  return nil
end

--- The `render/_config` case, when the tests project sets a key it may not,
--- or when it cannot be inspected to find out. The leading underscore keeps
--- the id apart from a document, because `discover` skips such names.
--- @param tests string tests directory
--- @return table|nil case
function M.project_check(tests)
  local block, err = cli.project_tests(tests)
  if err then
    return {
      id = 'render/_config',
      layer = 'render',
      status = 'skip',
      failure = { stage = 'discover', reason = 'project-inspect-failed', message = err },
    }
  end
  local problem = frontmatter.project_problem(block)
  if problem then
    return {
      id = 'render/_config',
      layer = 'render',
      status = 'fail',
      failure = { stage = 'discover', reason = 'project-tests-keys', message = problem },
    }
  end
  return nil
end

--- Inspect every document and plan its cases, in document and format order.
---
--- A case that needs no render, such as a skipped document, is added as it
--- is. The entries go into a table of the caller, so the ones made before an
--- error are not lost.
--- @param options table
--- @param documents table[]
--- @param descriptors table `run.extension-test` descriptors
--- @param layer string which layer the cases belong to
--- @param log_dir string
--- @param entries table[] filled with plans, and with `{case}` for a case that needs no render
local function plan_documents(options, documents, descriptors, layer, log_dir, entries)
  local context = { tests = options.tests, log_dir = log_dir }
  local function add(case)
    entries[#entries + 1] = { case = case }
  end

  for _, document in ipairs(documents) do
    local base_id = layer .. '/' .. document.relative:gsub('%.qmd$', '')
    local stem = pandoc.path.filename(document.relative):gsub('%.qmd$', '')
    local function add_document(status, stage_name, reason, message, warnings)
      add({
        id = base_id,
        layer = layer,
        status = status,
        target = { document = document.relative },
        diagnostics = { errors = {}, warnings = warnings or {} },
        failure = { stage = stage_name, reason = reason, message = message },
      })
    end

    -- A project is read through the document that carries its block, and
    -- from its own directory, so Quarto merges its own project file.
    local inspected, inspect_cwd = document.absolute, options.tests
    if document.project then
      local main, main_err = M.project_main(document.absolute)
      if not main then
        add_document('fail', 'inspect', 'inspect-failed', main_err)
        goto continue
      end
      inspected, inspect_cwd = main, document.absolute
    end

    local info, inspect_err = cli.inspect(inspected, inspect_cwd)
    if not info then
      add_document('fail', 'inspect', 'inspect-failed', inspect_err)
      goto continue
    end

    do
      local spec, problem = frontmatter.spec(info.tests)
      if problem then
        add_document('fail', 'discover', 'front-matter-invalid', problem)
        goto continue
      end
      local run_warnings = frontmatter.unknown_run_keys(spec.run)
      if document.project then
        for _, entry in ipairs(collect(document.absolute)) do
          local path = util.join(document.absolute, entry.relative)
          if not entry.project and path ~= inspected and frontmatter.declares_tests(path) then
            run_warnings[#run_warnings + 1] = string.format(
              '`%s` sets `_quarto.tests`, which a project case does not read; move the block to `%s`',
              entry.relative, pandoc.path.filename(inspected))
          end
        end
      end
      local reason = frontmatter.skip_reason(spec.run)
      if reason then
        add_document('skip', 'discover', 'skipped', reason, run_warnings)
        goto continue
      end
      local settings, options_err = frontmatter.options(spec.run, descriptors, stem)
      if options_err then
        add_document('fail', 'inspect', 'options-invalid', options_err, run_warnings)
        goto continue
      end
      local exhaustive = settings.warnings == 'exhaustive' and not document.ignores_exhaustive
      if exhaustive then
        local has_no_errors = false
        for _, entry in ipairs(spec.formats) do
          if entry.policy == 'noErrors' then
            has_no_errors = true
            break
          end
        end
        if not has_no_errors then
          add_document('fail', 'inspect', 'options-invalid',
            '`warnings: exhaustive` needs `noErrors` on at least one format, because q2 allows an expected warning only there',
            run_warnings)
          goto continue
        end
      end

      local default_policy = document.default_policy or 'noErrorsOrWarnings'
      local targets = spec.formats
      if not spec.has_format_keys then
        targets = {}
        for _, name in ipairs(info.formats) do
          targets[#targets + 1] = { name = name, policy = default_policy, assertions = {} }
        end
      end

      context.document = document
      context.inspected = inspected
      context.settings = settings
      context.exhaustive = exhaustive
      context.check = document.origin == 'tests' and settings.check or nil
      context.layer = layer
      context.run_warnings = run_warnings
      -- The names `quarto inspect` gives for the document of a project are
      -- those of a single render of that document, not of the project.
      if document.project then
        context.output_files = {}
        context.output_dir = nil
        context.fallback_output_file = nil
        context.support_dir = info.lib_dir
          and util.join(document.absolute, info.output_dir or '.', info.lib_dir) or nil
      else
        context.output_files = info.output_files
        context.output_dir = info.output_dir
        context.fallback_output_file = M.fallback_output_file(document.absolute)
        context.support_dir = nil
      end
      for round, target in ipairs(targets) do
        if target.problem then
          add({
            id = base_id .. '/' .. target.name,
            layer = layer,
            status = 'fail',
            target = { kind = document.origin, document = document.relative, format = target.name },
            diagnostics = { errors = {}, warnings = run_warnings },
            failure = { stage = 'discover', reason = target.problem.reason, message = target.problem.message },
          })
        else
          entries[#entries + 1] = plan(context, target, round)
        end
      end
    end

    ::continue::
  end
end

--- Render a list of documents and judge each result.
---
--- Every document is inspected before the first render, so no render runs
--- while Quarto creates the project cache. A case is emitted once every
--- earlier one is, so the order does not depend on the number of jobs.
---
--- Staging is the caller's responsibility, so the smoke layer can generate
--- documents into an already-staged project rather than staging twice.
--- @param options table
--- @param documents table[]
--- @param descriptors table `run.extension-test` descriptors
--- @param layer string which layer the cases belong to
--- @param emit function(case)
function M.execute(options, documents, descriptors, layer, emit)
  local log_dir = util.join(options.tests, '_results', 'logs')
  -- Quarto creates the parent of `--log` itself, but a run whose log cannot be
  -- written loses the log rule silently, so it is not left to undocumented
  -- behaviour.
  pcall(pandoc.system.make_directory, log_dir, true)

  local entries, emitted = {}, 0
  local function emit_entry(entry)
    for _, warning in ipairs(entry.run_warnings or {}) do
      table.insert(entry.case.diagnostics.warnings, warning)
    end
    emit(entry.case)
  end
  local function emit_ready()
    while entries[emitted + 1] and entries[emitted + 1].case do
      emitted = emitted + 1
      emit_entry(entries[emitted])
    end
  end

  -- The documents planned before an error still run, and every case that is
  -- ready is emitted before the error is raised again.
  local planned_ok, plan_error = pcall(plan_documents, options, documents, descriptors, layer, log_dir, entries)
  local ran_ok, run_error = pcall(function()
    local plans = {}
    for _, entry in ipairs(entries) do
      if not entry.case then
        plans[#plans + 1] = entry
      end
    end
    emit_ready()
    for _, batch in ipairs(M.batches(plans, options.jobs)) do
      M.run_batch(batch, options.jobs)
      emit_ready()
    end
  end)
  if not ran_ok then
    for index = emitted + 1, #entries do
      if entries[index].case then
        emit_entry(entries[index])
      end
    end
    error(run_error, 0)
  end
  if not planned_ok then
    error(plan_error, 0)
  end
end

--- Run the render layer.
--- @param options table
--- @param descriptors table `run.extension-test` descriptors
--- @param emit function(case)
function M.run(options, descriptors, emit)
  local discovered = M.discover(options.root, options.tests)
  if options.filter then
    discovered = M.filter(discovered, options.filter)
  end
  local documents = shard.filter(discovered, options.shard)
  local first_shard = shard.is_first(options.shard)
  if #documents == 0 and not first_shard then
    return
  end
  if #discovered == 0 then
    emit({
      id = 'render/discover',
      layer = 'render',
      status = 'skip',
      failure = {
        stage = 'discover',
        reason = 'no-test-document',
        message = 'no `tests/*.qmd`, `example.qmd` or `template.qmd` to render',
      },
    })
    return
  end

  local projects = M.project_dirs(documents)
  local staged, reason, message = stage.prepare(options.root, options.tests, projects)
  if not staged then
    emit({
      id = 'render/stage',
      layer = 'render',
      status = reason == 'nothing-to-stage' and 'skip' or 'fail',
      failure = { stage = 'stage', reason = reason, message = message },
    })
    return
  end

  -- Inspected after staging, so the project is in the state the renders see.
  local config_case = first_shard and not options.filter and M.project_check(options.tests)
  if config_case then
    emit(config_case)
  end

  local ok, err = pcall(M.execute, options, documents, descriptors, 'render', emit)

  stage.unstage(options.tests, projects)

  if not ok then
    emit({
      id = 'render/harness',
      layer = 'render',
      status = 'fail',
      failure = { stage = 'render', reason = 'harness-error', message = tostring(err) },
    })
  end
end

return M
