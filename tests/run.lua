--- Extension Test - the framework's own tests.
---
--- Run with the Pandoc that Quarto ships, from the repository root:
---
---     quarto pandoc lua tests/run.lua
---
--- Two kinds of check. The unit tests call a module directly. The fixture
--- tests run the whole runner against a small extension built to produce one
--- outcome, and assert on the result JSON, because the JSON is the contract
--- the catalogue reads and a change to it is a change to that contract.

local here = (arg and arg[0] or 'tests/run.lua'):match('(.*)tests/run%.lua$') or './'
local module_dir = here .. '_extensions/extension-test/_modules'
local vendor_dir = here .. '_extensions/extension-test/_vendor/quarto-wizard'

package.path = table.concat({
  module_dir .. '/?.lua', vendor_dir .. '/?.lua', package.path }, ';')

local util = require('util')
local schema = require('schema')
local values = require('values')
local emit = require('emit')
local report = require('report')
local conformance = require('conformance')
local coverage = require('coverage')
local vocabulary = require('vocabulary')
local log = require('log')
local cli = require('cli')
local frontmatter = require('frontmatter')
local assertions = require('assert')

local RUNNER = here .. '_extensions/extension-test/run.lua'
local FIXTURES = here .. 'tests/fixtures'

--- Where the degraded runs copy the framework to, and clean up after.
local DEGRADED = here .. 'tests/_results/degraded'

local passed, failed = 0, 0

--- Record one assertion.
local function check(ok, description, detail)
  if ok then
    passed = passed + 1
    io.stdout:write('ok   ', description, '\n')
  else
    failed = failed + 1
    io.stdout:write('FAIL ', description, '\n')
    if detail then
      io.stdout:write('     ', tostring(detail), '\n')
    end
  end
end

local function equal(actual, expected, description)
  check(actual == expected, description,
    string.format('expected %s, got %s', tostring(expected), tostring(actual)))
end

--- Run the runner against this repository, which vendors one file itself.
local function run_self()
  local json = here .. 'tests/_results/self.json'
  local command = string.format(
    'quarto pandoc lua %s --root %s --tests %s --json %s --tap /dev/null --quiet --layer conformance',
    util.shell_quote(RUNNER), util.shell_quote(here), util.shell_quote(here .. 'tests'),
    util.shell_quote(json))
  util.capture(command)
  local text = util.read_file(json)
  if not text then
    return nil
  end
  local ok, parsed = pcall(pandoc.json.decode, text, false)
  return ok and parsed or nil
end

--- Run the runner against a fixture and return the parsed result.
--- @param name string fixture directory name
--- @param extra string|nil extra arguments
--- @param env string|nil variable assignments put before the command, ending with a space
--- @return table|nil results, string output
local function run_fixture(name, extra, env)
  local root = util.join(FIXTURES, name)
  local tests = util.join(root, '_t')
  local json = util.join(tests, 'results.json')
  util.remove_tree(util.join(tests, '_results'))
  util.remove_tree(util.join(tests, 'generated'))
  util.remove_tree(util.join(tests, '_output'))

  local command = string.format(
    '%squarto pandoc lua %s --root %s --tests %s --json %s --tap /dev/null --quiet',
    env or '', util.shell_quote(RUNNER), util.shell_quote(root),
    util.shell_quote(tests), util.shell_quote(json))
  if extra then
    command = command .. ' ' .. extra
  end
  local _, output = util.capture(command)

  local text = util.read_file(json)
  if not text then
    return nil, output
  end
  local ok, parsed = pcall(pandoc.json.decode, text, false)
  if not ok then
    return nil, output
  end
  return parsed, output
end

--- Write a script that stands in for a program.
--- @param path string
--- @param text string
local function write_executable(path, text)
  util.write_file(path, text)
  util.capture('chmod +x ' .. util.shell_quote(path))
end

--- Run the runner with `--stage` or `--unstage` against a fixture.
---
--- The two streams are read from separate files, because `--stage` keeps its
--- standard output for document paths. The command is a group, because
--- `util.capture` appends `2>&1`, which would otherwise merge them.
--- @param name string fixture directory name
--- @param flag string `--stage`, `--unstage`, or both
--- @return integer code, string stdout, string stderr
local function run_stage(name, flag)
  local root = util.join(FIXTURES, name)
  local results = here .. 'tests/_results'
  pandoc.system.make_directory(results, true)
  local out_path = util.join(results, 'stage-stdout.txt')
  local err_path = util.join(results, 'stage-stderr.txt')
  local command = string.format('{ quarto pandoc lua %s --root %s --tests %s %s > %s 2> %s; }',
    util.shell_quote(RUNNER), util.shell_quote(root), util.shell_quote(util.join(root, '_t')),
    flag, util.shell_quote(out_path), util.shell_quote(err_path))
  local code = util.capture(command)
  return code, util.read_file(out_path) or '', util.read_file(err_path) or ''
end

--- Run a copy of the framework whose own descriptors are missing.
---
--- `M.run` continues with empty descriptors when it cannot read them, so this
--- is the path where nothing validates a manifest before it is walked. It
--- cannot be reached from a fixture, because the descriptors belong to the
--- framework rather than to the repository under test.
--- @param name string fixture directory name
--- @param removed string descriptor file to remove from the copy
--- @return table|nil results, string output
local function run_without_descriptors(name, removed)
  local copy = DEGRADED
  util.remove_tree(copy)
  local ok, copy_err = util.copy_tree(here .. '_extensions/extension-test',
    util.join(copy, 'extension-test'))
  if not ok then
    util.remove_tree(copy)
    return nil, tostring(copy_err)
  end
  os.remove(util.join(copy, 'extension-test', removed))

  local root = util.join(FIXTURES, name)
  local json = util.join(copy, 'results.json')
  local command = string.format(
    'quarto pandoc lua %s --root %s --tests %s --json %s --tap /dev/null --quiet --layer conformance',
    util.shell_quote(util.join(copy, 'extension-test', 'run.lua')),
    util.shell_quote(root), util.shell_quote(util.join(root, '_t')),
    util.shell_quote(json))
  local _, output = util.capture(command)

  -- The copy is the whole framework, vendored validator included. Read the
  -- result out of it, then take it away again, the way `run_fixture` cleans up
  -- after itself. Leaving it behind puts a second copy of the extension in the
  -- working tree after every run.
  local text = util.read_file(json)
  util.remove_tree(copy)
  if not text then
    return nil, output
  end
  local decoded, parsed = pcall(pandoc.json.decode, text, false)
  if not decoded then
    return nil, output
  end
  return parsed, output
end

--- Run a copy of the framework whose manifest declares a version nothing
--- else would produce by coincidence.
---
--- The real manifest and the runner's old hard-coded fallback both happened
--- to read `0.0.0` before the first release, so asserting `--version`
--- against the real manifest alone cannot fail: reverting the runner to a
--- constant would still agree with it. Diverging a copy, the way
--- `run_without_descriptors` diverges a copy to reach a path a fixture
--- cannot reach, is what makes the check able to fail.
--- @param version string a value nothing else would produce
--- @return string|nil reported, string|nil error
local function run_with_manifest_version(version)
  local copy = DEGRADED
  util.remove_tree(copy)
  local ok, copy_err = util.copy_tree(here .. '_extensions/extension-test',
    util.join(copy, 'extension-test'))
  if not ok then
    util.remove_tree(copy)
    return nil, tostring(copy_err)
  end

  local manifest = util.join(copy, 'extension-test', '_extension.yml')
  local text = util.read_file(manifest)
  local rewritten = text and text:gsub('version:%s*[^\r\n]+', 'version: ' .. version, 1)
  if not rewritten then
    util.remove_tree(copy)
    return nil, 'could not read ' .. manifest
  end
  util.write_file(manifest, rewritten)

  local command = string.format('quarto pandoc lua %s --version',
    util.shell_quote(util.join(copy, 'extension-test', 'run.lua')))
  local _, output = util.capture(command)
  util.remove_tree(copy)
  return util.trim(output), nil
end

--- Find the first case id a result document writes twice.
---
--- The result JSON is the contract the catalogue reads, and two cases sharing
--- one id in it is a defect: a reader keying on the id sees one of the two and
--- never learns which.
--- @param results table|nil
--- @return string|nil the duplicated id
local function duplicate_id(results)
  local seen = {}
  for _, entry in ipairs((results or {}).cases or {}) do
    if seen[entry.id] then
      return entry.id
    end
    seen[entry.id] = true
  end
  return nil
end

--- Find one case by the tail of its id.
local function find_case(results, suffix)
  for _, case in ipairs((results or {}).cases or {}) do
    if case.id:sub(-#suffix) == suffix or case.id:find(suffix, 1, true) then
      return case
    end
  end
  return nil
end

--- The status and the failure reason of a case, or `missing`.
local function verdict(case)
  return case and (case.status .. ' ' .. tostring(case.failure and case.failure.reason)) or 'missing'
end

--- The verdict of the case whose id ends with `suffix`, or holds it.
local function outcome(results, suffix)
  return verdict(find_case(results, suffix))
end

io.stdout:write('# values\n')

do
  -- The invariant the smoke layer rests on: a derived value always satisfies
  -- the descriptor it came from, or the descriptor is reported undecidable.
  -- Anything else means the generator can emit input an extension's own
  -- contract rejects, and a smoke failure would no longer be the extension's
  -- fault.
  local types = { 'string', 'number', 'integer', 'boolean', 'array', 'object', 'content' }
  local extras = {
    {}, { minLength = 6 }, { maxLength = 2 }, { minimum = 5 }, { maximum = -3 },
    { multipleOf = 4 }, { minItems = 3 }, { enum = { 'a', 'b' } }, { const = 'fixed' },
    { default = 'given' }, { pattern = '^[a-z]+$' }, { pattern = '^\\d+$' },
    { format = 'uri' }, { examples = { 'sample' } },
  }
  local violations, undecidable, total = 0, 0, 0
  for _, kind in ipairs(types) do
    for _, extra in ipairs(extras) do
      local descriptor = { type = kind }
      for key, value in pairs(extra) do
        descriptor[key] = value
      end
      total = total + 1
      local value, ok = values.derive(descriptor)
      if ok then
        if not values.validates(value, descriptor) then
          violations = violations + 1
        end
      else
        undecidable = undecidable + 1
      end
    end
  end
  equal(violations, 0, string.format(
    'every derived value satisfies its descriptor (%d combinations, %d undecidable)',
    total, undecidable))
end

equal(select(2, values.derive({ type = 'string', const = 'fixed' })), true,
  'a const value is derivable')
equal(values.derive({ type = 'string', const = 'fixed' }), 'fixed',
  'a const value wins over every other candidate')
equal(values.derive({ type = 'string', default = 'given', enum = { 'given', 'other' } }), 'given',
  'a default wins over an enum')
equal(select(2, values.derive({ type = 'string', pattern = '^zzz%-only%-this$' })), false,
  'a pattern no candidate satisfies is undecidable rather than guessed')

io.stdout:write('# emit\n')

equal(emit.scalar('plain'), 'plain', 'a plain string needs no quoting')
equal(emit.scalar('has: colon'), '"has: colon"', 'a colon forces quoting')
equal(emit.scalar('true'), '"true"', 'a string that reads as a boolean is quoted')
equal(emit.scalar('12'), '"12"', 'a string that reads as a number is quoted')
equal(emit.scalar(true), 'true', 'a real boolean is not quoted')
equal(emit.scalar(3), '3', 'an integer keeps its integer form')
check(emit.shortcode('name', { 'a b' }, {}):find('"a b"', 1, true) ~= nil,
  'a shortcode argument containing a space is quoted')
check(emit.shortcode('name', {}, { key = true }):find('key="true"', 1, true) ~= nil,
  'a boolean attribute is written as text, because Pandoc attributes are text')

io.stdout:write('# report\n')

equal(report.yaml_scalar('ERROR: broke'), '"ERROR: broke"',
  'a TAP diagnostic containing a colon stays a quoted scalar')
equal(report.yaml_scalar('say "hi"'), '"say \\"hi\\""',
  'a quote inside a TAP diagnostic is escaped')

do
  local with_check = report.new({})
  report.add(with_check, { id = 'render/a/html', layer = 'render', status = 'pass',
    assertions = { { id = 'check', kind = 'check', status = 'skip' } } })
  equal(report.finalise(with_check).tier, 'check', 'tier is check when a check entry is present')
  local without = report.new({})
  report.add(without, { id = 'render/a/html', layer = 'render', status = 'pass',
    assertions = { { id = 'printsMessage/1', kind = 'printsMessage', status = 'pass' } } })
  equal(report.finalise(without).tier, 'render', 'tier stays render without a check entry')
end

io.stdout:write('# vocabulary\n')

do
  local cases = {
    { 'noErrors', 'executed', false },
    { 'shouldError', 'executed', false },
    { 'ensureFileRegexMatches', 'executed', false },
    { 'ensureTypstFileRegexMatches', 'executed', false },
    { 'printsMessage', 'executed', false },
    { 'fileExists', 'executed', false },
    { 'ensureDocxRegexMatches', 'executed', true },
    { 'ensureHtmlElements', 'known', false },
    { 'dom-parity', 'known', false },
    { 'postRenderCleanup', 'known', true },
    { 'ensurePptxLayout', 'known', true },
    { 'ensureLlmsTxtExists', 'known', true },
    { 'ensureFileRegexMatch', 'unknown', true },
  }
  for _, case in ipairs(cases) do
    local kind = vocabulary.classify(case[1])
    check(kind.class == case[2] and kind.q2_rejects == case[3],
      string.format('`%s` is %s, and q2 %s it', case[1], case[2], case[3] and 'rejects' or 'accepts'),
      kind.class .. ' ' .. tostring(kind.q2_rejects))
  end
  check(vocabulary.is_policy('noErrors') and not vocabulary.is_policy('printsMessage'),
    'only the three log rule keys are policy keys')
  local keys = vocabulary.known_keys()
  check(util.contains(keys, 'ensureHtmlElements') and util.contains(keys, 'noErrors')
    and not util.contains(keys, 'run'),
    'the list of valid keys holds executed and known keys, and not `run`')
end

do
  local null = pandoc.json.null
  local function selection_of(tests, settings)
    local spec = frontmatter.spec(tests)
    return vocabulary.q2_selection(spec, settings or {})
  end
  local function summary(selection)
    return tostring(selection.included) .. ' ' .. tostring(selection.reason)
  end

  equal(summary(selection_of({ html = { ensureFileRegexMatches = { { 'a' } } } })), 'true nil',
    'a document with executed keys q2 accepts goes to q2')
  equal(summary(selection_of({ typst = { noErrors = true, shouldError = true } })), 'true nil',
    'a policy conflict stays in, because q2 gives the same verdict')
  equal(summary(selection_of({ html = { fileExists = { outputPath = 'a' } } })), 'true nil',
    'fileExists is something that q2 can judge')
  equal(summary(selection_of({ typst = { ensureTypstFileRegexMatches = { { 'a' } } } })), 'true nil',
    'a Typst pattern is something that q2 can judge')
  for _, tests in ipairs({
    { html = null },
    { revealjs = null, html = { noErrors = true } },
    { html = { noErrorsOrWarnings = true } },
    { html = { ensureFileRegexMatches = { {}, { 'a' } } } },
    { html = { ensureHtmlElements = { { 'p' } } } },
  }) do
    equal(summary(selection_of(tests)), 'false nothing that q2 can judge',
      'a document with nothing to judge goes out: ' .. pandoc.json.encode(tests))
  end
  equal(summary(selection_of({ html = null, revealjs = { ensureFileRegexMatches = { { 'a' } } } })), 'true nil',
    'one format with a pattern is enough')
  local marked = selection_of({ html = { ensureFileRegexMatches = { { 'a' } } } }, { q2 = 'why' })
  equal(summary(marked) .. ' ' .. tostring(marked.marked), 'false why true', 'a q2 mark takes the document out')
  local unjudged = selection_of({ html = { noErrors = true } }, { q2 = 'why' })
  equal(summary(unjudged) .. ' ' .. tostring(unjudged.marked), 'false nothing that q2 can judge nil',
    'a mark does not list a document that q2 cannot judge')
  equal(summary(selection_of(nil)), 'false no format keys, so q2 call test skips it',
    'a document without format keys goes out')
  equal(summary(selection_of({ run = { skip = true } })), 'false no format keys, so q2 call test skips it',
    'a run block alone is not a format key')
  equal(summary(selection_of({ docx = { ensureDocxRegexMatches = { {}, { 'x' } } } })),
    'false `docx.ensureDocxRegexMatches` is a key that q2 call test rejects', 'a key q2 rejects takes the document out')
  equal(summary(selection_of({ html = { ensurePptxLayout = {} } })),
    'false `html.ensurePptxLayout` is a key that q2 call test rejects', 'a known key q2 rejects takes the document out')
  equal(summary(selection_of({ html = { ensureNothing = {} } })),
    'false `html.ensureNothing` is a key that q2 call test rejects', 'an unknown key takes the document out')
  for _, item in ipairs({
    { level = 'INFO', regex = 'Output created' },
    { level = 'ERROR', regex = 'x', negate = true },
    { level = 'WARN', regex = 'x', count = 1 },
  }) do
    equal(summary(selection_of({ html = { noErrors = true, printsMessage = item } })),
      'false `html.printsMessage` matches the quarto-cli log, and q2 matches its own diagnostics',
      'printsMessage takes the document out at level ' .. item.level)
  end
  equal(summary(selection_of({ html = { noErrors = true } }, { warnings = 'exhaustive' })),
    'false `warnings: exhaustive` is a rule of this runner only', 'warnings: exhaustive takes the document out')
  equal(summary(selection_of({ html = { fileExists = {} } }, { warnings = 'default' })), 'true nil',
    'warnings: default stays in')
  equal(summary(selection_of({ html = { shouldError = true } }, { errors = 'strict' })),
    'false `errors: strict` is a rule of this runner only', 'errors: strict takes a shouldError document out')
  equal(summary(selection_of({ html = { fileExists = {} } }, { errors = 'strict' })), 'true nil',
    'errors: strict leaves a document without shouldError in, so a project default does not empty the q2 run')
  equal(summary(selection_of({ html = { shouldError = true } }, { errors = 'default' })), 'true nil',
    'errors: default stays in')
  equal(selection_of({ docx = { ensureDocxRegexMatches = { {} } }, html = { printsMessage = {} } }).reason,
    '`docx.ensureDocxRegexMatches` is a key that q2 call test rejects', 'the first reason in format order wins')
end

io.stdout:write('# log\n')

do
  -- The records below are the shapes measured from quarto-cli with
  -- `--log-format json-stream`: Lua filter output in one INFO record, and a
  -- missing shortcode wrapped in ANSI colour codes with a trailing reset.
  local text = table.concat({
    '{"msg":"(W) veil: undeclared group x\\nsecond line\\n(E) veil: boom\\nplain output\\n","level":20,"levelName":"INFO","loggerName":"default"}',
    '',
    '{"msg":"\\u001b[33mWARNING (/q/shortcodes.lua:461) Shortcode \'x\' not found\\n\\u001b[39m","level":20,"levelName":"INFO","loggerName":"default"}',
    '',
    '{"msg":"FATAL (/q/includes.lua:3) stop","level":20,"levelName":"INFO","loggerName":"default"}',
    '',
    '{"msg":"pandoc failed\\n  at step","level":40,"levelName":"ERROR","loggerName":"default"}',
    '',
    '{"msg":"cut off',
  }, '\n')
  local lines, incomplete = log.parse(text)
  local function at(index)
    return lines[index] and (lines[index].level .. ' ' .. lines[index].message) or 'nil'
  end
  equal(at(1), 'WARN veil: undeclared group x', 'a `(W)` line is a warning, without its marker')
  equal(at(2), 'INFO second line', 'a continuation line keeps the level of its record')
  equal(at(3), 'ERROR veil: boom', 'an `(E)` line is an error, without its marker')
  equal(at(4), 'INFO plain output', 'plain filter output stays at INFO')
  equal(at(5), "WARN WARNING (/q/shortcodes.lua:461) Shortcode 'x' not found",
    'a WARNING line inside colour codes is a warning, and the reset code is dropped')
  equal(at(6), 'ERROR FATAL (/q/includes.lua:3) stop', 'a FATAL line is an error')
  equal(at(7), 'ERROR pandoc failed', 'a record at ERROR gives error lines')
  equal(at(8), 'ERROR   at step', 'every line of an ERROR record is an error line')
  equal(#lines, 8, 'empty lines between records and inside messages give no log line')
  check(incomplete, 'an incomplete last record is reported')

  -- Pandoc writes its own diagnostics as `[WARNING] ` in one record and the
  -- text in the next (measured with a missing image in a DOCX render).
  local pandoc_lines = log.parse(table.concat({
    '{"msg":"[WARNING] ","level":20,"levelName":"INFO","loggerName":"default"}',
    '{"msg":"Could not fetch resource x.png\\n  Replacing image with description.\\n","level":20,"levelName":"INFO","loggerName":"default"}',
    '{"msg":"[ERROR] inline failure","level":20,"levelName":"INFO","loggerName":"default"}',
  }, '\n'))
  equal(pandoc_lines[1] and (pandoc_lines[1].level .. ' ' .. pandoc_lines[1].message), 'WARN Could not fetch resource x.png',
    'a Pandoc [WARNING] marker raises the line that follows it')
  equal(pandoc_lines[2] and pandoc_lines[2].level, 'INFO', 'only the first line after the marker is raised')
  equal(pandoc_lines[3] and (pandoc_lines[3].level .. ' ' .. pandoc_lines[3].message), 'ERROR inline failure',
    'a Pandoc [ERROR] marker on the same line is an error, without its marker')

  -- quarto-cli logs Pandoc's stderr one pipe read at a time, and
  -- `quarto.log.warning` writes `(W)`, its text and the newline in separate
  -- calls, so a read can end between them (measured with a shortcode that
  -- pauses after writing the marker).
  local function parsed(records)
    local out = {}
    for _, line in ipairs(log.parse(table.concat(records, '\n'))) do
      out[#out + 1] = line.level .. ' ' .. line.message
    end
    return table.concat(out, '|')
  end
  local function record(msg)
    return '{"msg":' .. pandoc.json.encode(msg) .. ',"level":20,"levelName":"INFO","loggerName":"default"}'
  end
  equal(parsed({ record('(W)'), record(' split: on purpose\n'), record('Output created: x.html\n') }),
    'WARN split: on purpose|INFO Output created: x.html',
    'a `(W)` marker that ends a record raises the text in the next record')
  equal(parsed({ record('(E)'), record(' boom'), record('\n') }), 'ERROR boom',
    'an `(E)` line split over three records is one error line')
  equal(parsed({ record('(W)'), record(' first'), record(' second'), record('\n') }), 'WARN first second',
    'a warning with several arguments, each in its own record, is one warning line')
  equal(parsed({ record('done\n(W)'), record(' late\n') }), 'INFO done|WARN late',
    'a marker after a complete line in the same record still joins the next record')
  equal(parsed({ record('metadata'), record('lang: en\n') }), 'INFO metadata|INFO lang: en',
    'a record without a newline and without a marker stays its own line')
  -- Typst writes its compile warnings in lower case, at INFO, and a read can
  -- end inside the source excerpt (measured with an unknown `mainfont`).
  equal(parsed({
      record('[typst]: Compiling doc.typ to doc.pdf...'),
      record('warning: unknown font family: nosuchfont\n    ┌─ doc.typ:260:17\n    │\n260 │   set text(font: fon'),
      record('t) if font != none\n'),
    }),
    'INFO [typst]: Compiling doc.typ to doc.pdf...|WARN warning: unknown font family: nosuchfont'
      .. '|INFO     ┌─ doc.typ:260:17|INFO     │|INFO 260 │   set text(font: fon|INFO t) if font != none',
    'a Typst `warning:` line is a warning, and its source excerpt stays at INFO')
  equal(parsed({ record('(W) warn text'), record('Output created: x.html\n') }),
    'WARN warn text|INFO Output created: x.html',
    'an open warning line is not joined to a record that does not continue it')

  local none, none_incomplete, none_missing = log.read(util.join(here, 'tests/_results/no-such.log'))
  check(#none == 0 and none_incomplete == false, 'a missing log file gives no log line and no error')
  check(none_missing == true, 'a missing log file is reported as missing, not read as a clean log')
  local empty_log = util.join(here, 'tests/_results/empty.log')
  util.write_file(empty_log, '')
  local _, _, empty_missing = log.read(empty_log)
  check(empty_missing == true, 'an empty log file is reported as missing, not read as a clean log')
  os.remove(empty_log)

  equal(log.normalise_level('warning'), 'WARN', '`warning` in any case is WARN')
  equal(log.normalise_level('Error'), 'ERROR', 'a level in mixed case is accepted')
  equal(log.normalise_level('LOUD'), nil, 'an unknown level is refused')
  equal(table.concat(log.messages_at(lines, 'WARN'), '|'),
    "veil: undeclared group x|WARNING (/q/shortcodes.lua:461) Shortcode 'x' not found",
    'the messages at one level keep their order')
end

io.stdout:write('# cli\n')

do
  local text = pandoc.json.encode({
    formats = {
      typst = { pandoc = { ['output-file'] = 'doc.typ' }, metadata = {} },
      html = {
        pandoc = { ['output-file'] = 'doc.html' },
        metadata = { _quarto = { tests = { run = { ['extension-test'] = { timeout = 5 } } } } },
      },
    },
    project = { config = { project = { ['output-dir'] = 'out' } } },
  })
  local info, err = cli.parse_inspect(text)
  check(info ~= nil, 'an inspect result with formats is read', err)
  equal(table.concat(info.formats, ','), 'html,typst', 'the formats come back sorted')
  equal(info.output_files.html, 'doc.html', 'the output file of each format is kept')
  equal(info.output_dir, 'out', 'the project output directory is kept')
  equal(info.tests.run['extension-test'].timeout, 5,
    '`_quarto.tests` is read from the first sorted format')

  local bad, bad_err = cli.parse_inspect('not json')
  check(bad == nil and bad_err ~= nil, 'an inspect result that is not JSON is an error')
  local no_meta, no_meta_err = cli.parse_inspect(pandoc.json.encode({ formats = { html = { pandoc = {} } } }))
  check(no_meta == nil and no_meta_err ~= nil,
    'a format without metadata is an error, not a document without a block')

  local command = cli.render_command('/t', '/t/doc.qmd', 'html', '/t/log.json', 30)
  check(command:find("quarto render '/t/doc.qmd' --to 'html'", 1, true) ~= nil
    and command:find("--log '/t/log.json' --log-level info --log-format json-stream", 1, true) ~= nil
    and command:find("cd '/t' && ", 1, true) == 1,
    'the render command writes a json-stream log at level info', command)
end

io.stdout:write('# frontmatter\n')

do
  local null = pandoc.json.null
  local spec, problem = frontmatter.spec({
    run = { skip = false, ['extension-test'] = { timeout = 5 } },
    html = { noErrors = true, ensureFileRegexMatches = { { 'a' } }, ensureHtmlElements = { { 'p' } } },
    revealjs = null,
    typst = { noErrors = true, shouldError = true },
    docx = { ensureFileRegexMatch = { { 'a' } } },
  })
  check(problem == nil and spec.has_format_keys, 'a valid block with format keys is read', problem)
  local names = {}
  for _, entry in ipairs(spec.formats) do
    names[#names + 1] = entry.name
  end
  equal(table.concat(names, ','), 'docx,html,revealjs,typst', 'format entries come in sorted order')
  local docx, html, revealjs, typst = spec.formats[1], spec.formats[2], spec.formats[3], spec.formats[4]
  equal(html.policy, 'noErrors', 'a policy key chooses the log rule')
  equal(#html.assertions, 2, 'executed and known keys become assertions, policy keys do not')
  equal(html.assertions[2].class, 'known', 'a known key keeps its class')
  equal(revealjs.policy, 'noErrorsOrWarnings', 'an empty format value renders under the default rule')
  check(revealjs.problem == nil, 'an empty format value is valid')
  equal(typst.problem and typst.problem.reason, 'policy-conflict', 'two policy keys conflict')
  equal(docx.problem and docx.problem.reason, 'unknown-assertion', 'an unknown key is reported')
  check(docx.problem and docx.problem.message:find('ensureFileRegexMatches', 1, true) ~= nil,
    'the unknown key message lists the valid keys')
  check(docx.problem and docx.problem.message:find('e7d4eab', 1, true) ~= nil,
    'the unknown key message names the q2 commit the key table tracks')

  local empty = frontmatter.spec(nil)
  check(not empty.has_format_keys and #empty.formats == 0, 'no block gives no format keys')
  local _, list_problem = frontmatter.spec({ 'html' })
  check(list_problem ~= nil, 'a block that is a list is invalid')
  local _, scalar_problem = frontmatter.spec('html')
  check(scalar_problem ~= nil, 'a block that is a scalar is invalid')
  local _, format_problem = frontmatter.spec({ html = { 'noErrors' } })
  check(format_problem ~= nil, 'a format value that is a list is invalid')

  local descriptors = schema.load_schema(here .. '_extensions/extension-test/test-schema.yml').options
  local settings, options_problem = frontmatter.options({ ['extension-test'] = { timeout = 5 } }, descriptors, 'doc')
  check(options_problem == nil and settings.timeout == 5 and settings.name == 'doc',
    'valid options are read, and the name defaults to the stem', options_problem)
  local defaults = frontmatter.options({}, descriptors, 'doc')
  equal(defaults.timeout, 300, 'the timeout defaults to 300 seconds')
  local _, bad_value = frontmatter.options({ ['extension-test'] = { timeout = 0 } }, descriptors, 'doc')
  check(bad_value ~= nil and bad_value:find('timeout', 1, true) ~= nil, 'a timeout below 1 is invalid', bad_value)
  for _, huge in ipairs({ 86401, 1e308 }) do
    local _, too_long = frontmatter.options({ ['extension-test'] = { timeout = huge } }, descriptors, 'doc')
    check(too_long ~= nil and too_long:find('timeout', 1, true) ~= nil and too_long:find('must be at most 86400', 1, true) ~= nil,
      'a timeout over one day is invalid, so a value with no integer form never reaches the timeout command: '
        .. tostring(huge), too_long)
  end
  local _, one_day = frontmatter.options({ ['extension-test'] = { timeout = 86400 } }, descriptors, 'doc')
  equal(one_day, nil, 'a timeout of one day is valid')
  local strict, strict_problem = frontmatter.options({ ['extension-test'] = { errors = 'strict' } }, descriptors, 'doc')
  check(strict_problem == nil and strict.errors == 'strict', '`errors: strict` is a valid option', strict_problem)
  local _, bad_errors = frontmatter.options({ ['extension-test'] = { errors = 'exit' } }, descriptors, 'doc')
  check(bad_errors ~= nil and bad_errors:find('errors', 1, true) ~= nil, '`errors` takes default or strict only',
    bad_errors)
  local _, bad_key = frontmatter.options({ ['extension-test'] = { strict = true } }, descriptors, 'doc')
  check(bad_key ~= nil and bad_key:find('strict', 1, true) ~= nil, 'a removed option is invalid', bad_key)
  local decoded = frontmatter.options(pandoc.json.decode('{"extension-test": {"timeout": 6}}'), descriptors, 'doc')
  equal(math.type(decoded.timeout) .. ' ' .. tostring(decoded.timeout), 'integer 6',
    'a timeout that JSON decodes as a float is a whole number, so a message prints 6 and not 6.0')
  local unread_float = frontmatter.options({ ['extension-test'] = { timeout = 7.0 } }, {}, 'doc')
  equal(math.type(unread_float.timeout), 'integer', 'a float timeout is a whole number without descriptors too')
  local unread, unread_problem = frontmatter.options({ ['extension-test'] = { timeout = 7 } }, {}, 'doc')
  check(unread_problem == nil and unread.timeout == 7,
    'without readable descriptors the options are kept, not all reported as unknown', unread_problem)

  local probe = { ci = true, os = 'linux', has_command = function(name) return name == 'Rscript' end }
  equal(frontmatter.skip_reason({ skip = 'later' }, probe), 'later', 'a skip string is the reason')
  equal(frontmatter.skip_reason({ skip = true }, probe), 'skip: true', 'a skip flag gives a reason')
  equal(frontmatter.skip_reason({ ci = false }, probe), 'tests.run.ci is false', '`ci: false` skips on CI')
  equal(frontmatter.skip_reason({ os = { 'darwin' } }, probe), 'tests.run.os does not include linux',
    '`os` skips another system')
  equal(frontmatter.skip_reason({ not_os = 'linux' }, probe), 'tests.run.not_os includes linux',
    '`not_os` skips the named system')
  check(frontmatter.skip_reason({ requires_js = true }, probe) ~= nil, '`requires_js` skips the document')
  equal(frontmatter.skip_reason({ requires = { 'knitr' } }, probe), nil, 'an available engine does not skip')
  check(frontmatter.skip_reason({ requires = 'jupyter' }, probe) ~= nil, 'a missing engine skips')
  local unknown_engine = frontmatter.skip_reason({ requires = 'julia' }, probe)
  check(unknown_engine ~= nil and unknown_engine:find('does not know', 1, true) ~= nil,
    'an engine the runner does not know is named as such, not as a missing runtime', unknown_engine)
  equal(frontmatter.skip_reason({}, probe), nil, 'an empty `run` does not skip')

  local message = frontmatter.project_problem({
    run = { skip = true, ['extension-test'] = { timeout = 9 } },
    html = null,
  })
  check(message ~= nil and message:find('_quarto.tests.html', 1, true) ~= nil
    and message:find('_quarto.tests.run.skip', 1, true) ~= nil,
    'a project block that sets more than `run.extension-test` is reported, empty keys included', message)
  equal(frontmatter.project_problem({ run = { ['extension-test'] = { timeout = 9 } } }), nil,
    'a project block with only `run.extension-test` is valid')
  equal(frontmatter.project_problem(nil), nil, 'no project block is valid')
end

do
  local descriptors = schema.load_schema(here .. '_extensions/extension-test/test-schema.yml').options
  local settings = frontmatter.options({ ['extension-test'] = { check = 'bash _checks/x.sh' } }, descriptors, 'doc')
  equal(settings.check, 'bash _checks/x.sh', 'check is a runner option')
  for _, case in ipairs({
    { '', 'does not match required pattern' },
    { ' \t\n', 'does not match required pattern' },
    { 3, 'must be of type "string"' },
  }) do
    local bad, wording = case[1], case[2]
    local _, problem = frontmatter.options({ ['extension-test'] = { check = bad } }, descriptors, 'doc')
    check(problem ~= nil and problem:find('check', 1, true) ~= nil and problem:find(wording, 1, true) ~= nil,
      'check must be a string that is not empty or only whitespace: ' .. string.format('%q', tostring(bad)), problem)
  end
end

io.stdout:write('# assert\n')

do
  local compiled = schema._compile_pattern('^here$')
  check(assertions.matches('a\nhere\nb', compiled, true), 'an anchored pattern matches one line of a file')
  check(not assertions.matches('a\nhere\nb', compiled, false), 'without the line rule, the anchor is the whole text')
  check(assertions.matches('a\né\nb', schema._compile_pattern('a[\\s\\S]*b'), true),
    'a class of a shorthand and its opposite matches across lines')
  local dot = schema._compile_pattern('Backup.*enabled')
  check(not assertions.matches('Backup\nlater enabled', dot, true)
    and not assertions.matches('Backup\nlater enabled', dot, false),
    'a dot does not cross a line break, as in q2 and quarto-cli')
  check(assertions.matches('Backup is enabled', dot, true), 'a dot still matches within a line')
  check(assertions.matches('a.x', schema._compile_pattern('[.]x'), false), 'a dot inside a class stays literal')
  check(assertions.matches('100%\nmore', schema._compile_pattern('100%$'), true),
    'a literal percent before the end anchor keeps the anchor')

  local entries = assertions.pattern_pair('ensureFileRegexMatches', { { 'here', '^b$' }, { 'gone' } },
    'a\nhere\nb', true, 'doc.html')
  equal(#entries, 3, 'each pattern gives one entry')
  equal(entries[1].id, 'ensureFileRegexMatches/match/1', 'a match entry has its list and index')
  equal(entries[3].id, 'ensureFileRegexMatches/noMatch/1', 'a no-match entry has its list and index')
  check(entries[1].status == 'pass' and entries[2].status == 'pass' and entries[3].status == 'pass',
    'patterns that match and patterns that do not match pass')

  local failing = assertions.pattern_pair('ensureFileRegexMatches', { { 'absent' }, { 'here' } },
    'here', true, 'doc.html')
  equal(failing[1].message, 'not found in doc.html', 'a missing pattern says so')
  equal(failing[2].message, 'found in doc.html', 'a forbidden pattern says so')

  local no_patterns = assertions.pattern_pair('ensureFileRegexMatches', { {}, {} }, 'here', true, 'f')
  check(#no_patterns == 1 and no_patterns[1].status == 'fail'
    and no_patterns[1].message:find('assertion-invalid', 1, true) == 1,
    'an assertion with no pattern at all is invalid, not a silent pass')
  local empty_lists = assertions.pattern_pair('ensureFileRegexMatches', { {}, { 'x' } }, 'here', true, 'f')
  check(#empty_lists == 1 and empty_lists[1].status == 'pass', 'an empty match list is valid')
  local no_second = assertions.pattern_pair('ensureFileRegexMatches', { { 'here' } }, 'here', true, 'f')
  check(#no_second == 1 and no_second[1].status == 'pass', 'the no-match list is optional')
  local flat = assertions.pattern_pair('ensureFileRegexMatches', { 'here' }, 'here', true, 'f')
  check(#flat == 1 and flat[1].status == 'fail' and flat[1].message:find('assertion-invalid', 1, true) == 1,
    'a flat list of patterns is invalid')
  local refused = assertions.pattern_pair('ensureFileRegexMatches', { { '(x)+' } }, 'xx', true, 'f')
  check(refused[1].status == 'skip' and refused[1].message:find('pattern-unsupported', 1, true) == 1,
    'a pattern the compiler refuses is a skip')

  local lines = {
    { level = 'WARN', message = 'veil: undeclared group x' },
    { level = 'INFO', message = 'veil: undeclared group y' },
  }
  local printed = assertions.evaluate({
    { key = 'printsMessage', class = 'executed', value = { level = 'warning', regex = 'undeclared group' } },
    { key = 'printsMessage', class = 'executed', value = { { level = 'ERROR', regex = 'boom', negate = true },
      { level = 'DEBUG', regex = 'x' } } },
  }, { lines = lines }, true)
  equal(printed[1].status, 'pass', 'a WARN line matches `warning`')
  equal(printed[2].status, 'pass', 'a negated message that is absent passes')
  equal(printed[3].status, 'skip', 'a DEBUG entry is a skip, because the log is at info')
  local counted_lines = {
    { level = 'WARN', message = 'veil: undeclared group x' },
    { level = 'WARN', message = 'veil: undeclared group y' },
  }
  local function count_entry(value)
    return assertions.evaluate({ { key = 'printsMessage', class = 'executed', value = value } },
      { lines = counted_lines }, false)[1]
  end
  equal(count_entry({ level = 'WARN', regex = 'undeclared group', count = 2 }).status, 'pass',
    'count passes when exactly that many lines match')
  local too_few = count_entry({ level = 'WARN', regex = 'undeclared group', count = 3 })
  check(too_few.status == 'fail' and too_few.message == 'expected 3 WARN line(s) matching undeclared group, found 2',
    'count fails with the expected and the actual number', too_few.message)
  equal(count_entry({ level = 'WARN', regex = 'group x', count = 1 }).status, 'pass',
    'count 1 passes on a single match')
  for _, bad in ipairs({
    { level = 'WARN', regex = 'x', count = 0 },
    { level = 'WARN', regex = 'x', count = 1.5 },
    { level = 'WARN', regex = 'x', count = 1e308 },
    { level = 'WARN', regex = 'x', count = '1' },
    { level = 'WARN', regex = 'x', count = 1, negate = true },
  }) do
    local entry = count_entry(bad)
    check(entry.status == 'fail' and entry.message:find('assertion-invalid', 1, true) == 1,
      'an invalid count is assertion-invalid: ' .. tostring(bad.count) .. (bad.negate and ' with negate' or ''),
      entry.message)
  end
  local expected = {
    { key = 'printsMessage', class = 'executed', value = {
      { level = 'warning', regex = '^veil: undeclared group' },
      { level = 'WARN', regex = 'deprecated', negate = true },
      { level = 'ERROR', regex = 'boom' },
    } },
    { key = 'ensureFileRegexMatches', class = 'executed', value = { { 'x' } } },
  }
  local unexpected = assertions.unexpected_warnings(expected, {
    'veil: undeclared group x', 'option deprecated', 'boom', 'something else',
  })
  equal(table.concat(unexpected, '|'), 'option deprecated|boom|something else',
    'only warnings matched by an expected, non-negated WARN pattern are expected')
  equal(#assertions.unexpected_warnings({}, { 'any' }), 1, 'with no expected pattern, every warning is unexpected')
  equal(#assertions.unexpected_warnings(expected, {}), 0, 'no warning gives nothing unexpected')
  local _, unusable = assertions.unexpected_warnings({
    { key = 'printsMessage', class = 'executed', value = {
      { level = 'WARN', regex = '(x)+' },
      { regex = 'warns' },
      { level = 'ERROR', regex = 'boom' },
      { level = 'WARN', regex = 'y', negate = true },
    } },
  }, { 'warns' })
  check(#unusable == 2 and unusable[1]:find('pattern-unsupported', 1, true) ~= nil
    and unusable[2]:find('invalid', 1, true) ~= nil,
    'a refused pattern and an invalid entry are named as expecting nothing',
    table.concat(unusable or {}, ' | '))
  for _, value in ipairs({
    { regex = 'warns' },
    { level = 'WARN', regex = 'warns', count = 0 },
  }) do
    local missed, notes = assertions.unexpected_warnings(
      { { key = 'printsMessage', class = 'executed', value = value } }, { 'warns' })
    check(#missed == 1 and #notes == 1 and notes[1]:find('invalid', 1, true) ~= nil,
      'an entry that printsMessage rejects expects nothing, and is named: '
        .. (value.level and 'count 0' or 'a mapping without level'),
      table.concat(notes, ' | '))
  end

  local skipped, notes = assertions.evaluate({
    { key = 'ensureFileRegexMatches', class = 'executed', value = { { 'x' } } },
    { key = 'postRenderCleanup', class = 'known', q2_rejects = true, value = {} },
  }, { lines = {} }, true)
  equal(#skipped, 1, 'under shouldError, file assertions give no entry')
  check(#notes == 1 and notes[1]:find('shouldError', 1, true) ~= nil, 'under shouldError, a note says why')
  check(skipped[1].status == 'skip' and skipped[1].warnings and skipped[1].warnings[1]:find('q2', 1, true) ~= nil,
    'a known key that q2 rejects is a skip with a q2 warning')

  local scratch = util.join(here, 'tests/_results/assert')
  pcall(pandoc.system.make_directory, util.join(scratch, 'doc_files'), true)
  util.write_file(util.join(scratch, 'doc.html'), 'x')
  util.write_file(util.join(scratch, 'doc_files', 'style.css'), 'x')
  local files = assertions.evaluate({
    { key = 'fileExists', class = 'executed', value = { outputPath = 'doc.html', supportPath = 'style.css' } },
    { key = 'fileExists', class = 'executed', value = { supportPath = 'gone.css' } },
  }, { lines = {}, output_dir = scratch, support_dir = util.join(scratch, 'doc_files') }, false)
  check(files[1].status == 'pass' and files[2].status == 'pass', 'files that exist pass')
  check(files[3].status == 'fail' and files[3].id == 'fileExists/supportPath', 'a missing file fails')
  local no_runner = assertions.evaluate({ { key = 'ensureSomethingNew', class = 'executed', value = {} } },
    { lines = {} }, false)
  check(#no_runner == 1 and no_runner[1].status == 'skip',
    'an executed key without a runner is a skip, not a crash of the whole layer')
  local no_paths = assertions.evaluate({ { key = 'fileExists', class = 'executed', value = {} } },
    { lines = {}, output_dir = scratch, support_dir = scratch }, false)
  check(#no_paths == 1 and no_paths[1].status == 'fail'
    and no_paths[1].message:find('assertion-invalid', 1, true) == 1,
    'fileExists with no path is invalid, not a silent pass')

  util.write_file(util.join(scratch, 'doc.typ'), 'line\nhere\n')
  local typst = assertions.evaluate({
    { key = 'ensureTypstFileRegexMatches', class = 'executed', value = { { '^here$' }, { 'Backup' } } },
  }, { lines = {}, typ_path = util.join(scratch, 'doc.typ'), typ_label = 'doc.typ' }, false)
  check(typst[1].status == 'pass' and typst[2].status == 'pass', 'the kept Typst file is read')
  check(util.exists(util.join(scratch, 'doc.typ')),
    'the assertion leaves the kept Typst file in place; the render layer removes it')
  local preexisting = assertions.evaluate({
    { key = 'ensureTypstFileRegexMatches', class = 'executed', value = { { 'here' } } },
  }, { lines = {}, typ_path = util.join(scratch, 'doc.typ'), typ_label = 'doc.typ', typ_preexisting = true }, false)
  check(preexisting[1].status == 'fail' and preexisting[1].message:find('already existed', 1, true) ~= nil,
    'a Typst file that existed before the render is not read')
  os.remove(util.join(scratch, 'doc.typ'))
  local no_typ = assertions.evaluate({
    { key = 'ensureTypstFileRegexMatches', class = 'executed', value = { { 'here' } } },
  }, { lines = {}, typ_path = util.join(scratch, 'doc.typ'), typ_label = 'doc.typ' }, false)
  equal(no_typ[1].message, 'set keep-typ: true', 'a missing Typst file asks for keep-typ')

  local md = util.join(scratch, 'doc.md')
  util.write_file(md, 'Always here\n')
  local docx = util.join(scratch, 'doc.docx')
  util.capture(string.format('quarto pandoc %s -o %s', util.shell_quote(md), util.shell_quote(docx)))
  local word = assertions.evaluate({
    { key = 'ensureDocxRegexMatches', class = 'executed', q2_rejects = true, value = { {}, { 'Backup' } } },
  }, { lines = {}, output_path = docx, output_label = 'doc.docx' }, false)
  check(word[1].status == 'pass', 'a word that is not in the DOCX passes the no-match list')
  check(word[1].warnings and word[1].warnings[1]:find('q2', 1, true) ~= nil, 'a DOCX entry carries the q2 warning')
  local word_match = assertions.evaluate({
    { key = 'ensureDocxRegexMatches', class = 'executed', value = { { 'Always here' } } },
  }, { lines = {}, output_path = docx, output_label = 'doc.docx' }, false)
  check(word_match[1].status == 'pass', 'a word that is in the DOCX passes the match list')
  util.write_file(util.join(scratch, 'broken.docx'), 'not a zip')
  local broken = assertions.evaluate({
    { key = 'ensureDocxRegexMatches', class = 'executed', value = { { 'x' } } },
  }, { lines = {}, output_path = util.join(scratch, 'broken.docx'), output_label = 'broken.docx' }, false)
  equal(broken[1].status, 'fail', 'a DOCX that is not a ZIP file fails rather than crashing')

  equal(assertions.failure({ { status = 'pass' } }), nil, 'no failed entry gives no failure')
  equal(assertions.failure(failing), 'ensureFileRegexMatches/match/1 "absent" not found in doc.html (2 of 2 assertions failed)',
    'the failure names the first failed entry and the count')
  util.remove_tree(scratch)
end

io.stdout:write('# check\n')

do
  local check_hook = require('check')
  local tap = check_hook.parse_tap(table.concat({
    'TAP version 13', '1..5',
    'ok 1 - renders',
    'not ok 2 - slide count',
    'ok 3 - title # SKIP no title here',
    'not ok 4 - toast # todo later',
    'ok',
    '    not ok 1 - a subtest line',
    'okay, not TAP',
    '# a comment',
  }, '\n'))
  equal(#tap, 5, 'only top-level ok and not ok lines are TAP lines')
  equal(tap[1].description, 'renders', 'the description drops the number and the dash')
  equal(tap[2].ok, false, 'not ok is a failed line')
  equal(tap[3].directive, 'SKIP', 'a SKIP directive is read')
  equal(tap[3].description, 'title', 'the directive is not part of the description')
  equal(tap[3].reason, 'no title here', 'the reason follows the directive')
  equal(tap[4].directive, 'TODO', 'a directive is read in any case')
  equal(tap[5].ok and tap[5].description, '', 'a bare ok has an empty description')
  local colon = check_hook.parse_tap('ok 1 - title # SKIP: no title here\nnot ok 2 # TODO:later\n')
  equal(colon[1].directive and (colon[1].directive .. ' ' .. colon[1].reason), 'SKIP no title here',
    'a directive followed by a colon is read, and the colon is not part of the reason')
  equal(colon[2].directive and (colon[2].directive .. ' ' .. colon[2].reason), 'TODO later',
    'a colon with no space after it still ends the directive')
  local bailed = check_hook.parse_tap('ok 1 - first\nBail out! no browser\nnot ok 2 - after\n')
  check(#bailed == 2 and bailed[2].bail == true and bailed[2].reason == 'no browser',
    'a Bail out! line is read with its reason, and the lines after it are not', #bailed)

  local function grade(code, stdout, stderr, limited, elapsed)
    return check_hook.grade(code, stdout or '', stderr or '', limited or false, 30, elapsed or 0)
  end
  local function summary(result)
    local parts = {}
    for _, entry in ipairs(result.entries) do
      parts[#parts + 1] = entry.id .. ' ' .. entry.status
    end
    return table.concat(parts, '|')
  end

  local passing = grade(0, 'ok 1 - renders\nok 2 - title # SKIP no title\nnot ok 3 - toast # TODO later\n')
  equal(passing.status, 'pass', 'TAP with only ok, SKIP, and TODO lines passes')
  equal(summary(passing), 'check/1 pass|check/2 skip|check/3 skip', 'each TAP line is a check entry')
  equal(passing.entries[1].kind .. ' ' .. passing.entries[1].expected, 'check renders',
    'a TAP entry has kind check and the description as expected')
  equal(passing.entries[3].message, 'TODO later', 'a not ok TODO line is a skip that gives its reason')

  local not_ok = grade(0, 'ok 1 - first\nnot ok 2 - slide count\nnot ok 3 - toast\n')
  check(not_ok.status == 'fail' and not_ok.message == 'slide count',
    'a not ok line fails the check with exit 0, and the first one is the message', not_ok.message)
  equal(grade(0, 'not ok 7\n').message, 'not ok on TAP line 1', 'a not ok line with no description is named by position')
  equal(grade(0, 'ok 1 - first\r\nnot ok\r\n').status, 'fail', 'a bare not ok line with a CRLF ending still fails the check')

  local exit_fail = grade(3, '', 'first\nbrowser missing\n\n')
  check(exit_fail.status == 'fail' and exit_fail.message == 'browser missing',
    'a failing exit gives the last line of standard error', exit_fail.message)
  equal(summary(exit_fail) .. ' ' .. tostring(exit_fail.entries[1].message), 'check fail exit 3',
    'with no TAP line, one check entry records the exit code')
  equal(grade(1, '', '').message, 'the check exited 1', 'a silent failure names the exit code')
  local tap_then_exit = grade(2, 'ok 1 - fine\n', 'crashed after\n')
  check(tap_then_exit.status == 'fail' and tap_then_exit.message == 'crashed after' and #tap_then_exit.entries == 1,
    'a failing exit fails the check even when every TAP line passed', tap_then_exit.message)

  local plain = grade(0, 'Running 3 tests\n3 passed\n', '')
  equal(plain.status .. ' ' .. summary(plain), 'pass check pass', 'output that is not TAP gives one check entry')
  local on_stderr = grade(0, '', 'not ok 1 - on stderr\n')
  equal(on_stderr.status .. ' ' .. summary(on_stderr), 'pass check pass', 'a not ok line on standard error is not TAP')

  local skipped = grade(77, 'not ok 1 - ignored\n', '')
  equal(skipped.status .. ' ' .. summary(skipped), 'skip check skip', 'exit 77 is one skip entry, and the TAP lines are ignored')

  local stalled = grade(124, 'ok 1 - partial\n', '', true)
  check(stalled.status == 'timeout' and stalled.message == 'the check exceeded 30 seconds'
    and summary(stalled) == 'check fail',
    'exit 124 under a time limit is a timeout', stalled.message)
  equal(grade(124, '', '', false).status, 'fail', 'exit 124 without a time limit is an ordinary failure')
  equal(grade(137, '', '', true, 40).status, 'timeout', 'exit 137 after the limit and the grace period is a timeout')
  equal(grade(137, '', '', true, 3).status, 'fail', 'exit 137 before the time limit is an ordinary failure, such as the OOM killer')

  local bail = grade(0, 'ok 1 - first\nnot ok 2 - slide count\nBail out! no browser\nok 3 - later\n')
  check(bail.status == 'fail' and bail.message == 'no browser' and summary(bail) == 'check/1 pass|check/2 fail|check/3 fail',
    'Bail out! fails the check with exit 0, gives its reason as the message, and ends the TAP lines',
    bail.status .. ' ' .. tostring(bail.message) .. ' ' .. summary(bail))
  equal(grade(0, 'Bail out!\n').message, 'Bail out!', 'a Bail out! with no reason is named as such')
end

do
  local check_hook = require('check')
  -- The space and the quote in the path are the point: both reach a shell.
  local scratch = util.absolute(util.join(here, "tests/_results/check it's"))
  util.remove_tree(scratch)
  util.write_file(util.join(scratch, 'out.html'), 'x')
  local log_path = util.join(scratch, 'logs', 'case.check.log')
  local function run_check(command, timeout)
    return check_hook.run({
      tests = scratch, command = command, timeout = timeout or 30, log_path = log_path,
      env = { EXTENSION_TEST_OUTPUT = util.join(scratch, 'out.html'), EXTENSION_TEST_FORMAT = 'html' },
    })
  end

  local quoted = run_check([[printf 'ok 1 - %s\n' "it's quoted" | cat]])
  equal(quoted.entries[1] and quoted.entries[1].expected, "it's quoted",
    'the command reaches sh unchanged, quotes and pipe included')
  local env = run_check(
    '[ -f "$EXTENSION_TEST_OUTPUT" ] && [ "$EXTENSION_TEST_FORMAT" = html ]'
    .. ' && [ "$(pwd -P)" = "$(cd "$(dirname "$EXTENSION_TEST_OUTPUT")" && pwd -P)" ]')
  equal(env.status, 'pass', 'the variables and the working directory survive a path with a space and a quote')
  equal(run_check('cat').status, 'pass', 'a check that reads standard input gets an empty one and does not wait')
  local split = run_check('echo "ok 1 - out"; echo "not ok 2 - err" >&2')
  check(split.status == 'pass' and #split.entries == 1 and split.entries[1].id == 'check/1',
    'standard error stays out of the TAP lines', split.message)

  local failed = run_check('echo "to stdout"; echo "the reason" >&2; exit 4')
  check(failed.status == 'fail' and failed.message == 'the reason' and failed.log == log_path,
    'a failing command is graded and names its log', failed.message)
  local log_text = util.read_file(log_path) or ''
  check(log_text:find('to stdout', 1, true) ~= nil and log_text:find('the reason', 1, true) ~= nil
    and log_text:find('exit 4', 1, true) ~= nil,
    'the check log holds the exit code and both streams', log_text)
  check(not util.exists(log_path .. '.stdout') and not util.exists(log_path .. '.stderr'),
    'the stream files are removed once the log is written')

  if util.timeout_command() then
    equal(run_check('sleep 5', 1).status, 'timeout', 'a check over its time budget is a timeout')
  else
    io.stdout:write('skip a check over its time budget: neither timeout nor gtimeout is available\n')
  end
  util.remove_tree(scratch)
end

io.stdout:write('# conformance\n')

-- The licence rule is a rule about names, and the fixtures below can only ask
-- the filesystem they run on. A case-insensitive one answers for `LICENSE`
-- when the directory holds `license`, so it hides the half of the rule that
-- the Linux runner sees. These read the name alone.
check(conformance._is_licence_file('LICENSE'),
  'the licence rule accepts the name upstreams ship most often')
check(conformance._is_licence_file('license'),
  'the licence rule accepts a licence spelled in lower case')
check(conformance._is_licence_file('licence.md'),
  'the licence rule accepts the British spelling in lower case')
check(conformance._is_licence_file('Copying'),
  'the licence rule accepts a name spelled in mixed case')
check(not conformance._is_licence_file('licensed.lua'),
  'the licence rule refuses a name that merely starts like a licence')
check(not conformance._is_licence_file('sample.lua'),
  'the licence rule refuses a vendored module')

-- Pandoc refuses a quoted scalar that closes before its end, so the schema
-- reader must refuse it too, or a `_schema.yml` that Quarto cannot read passes.
do
  local unescaped, unescaped_err = schema._parse_yaml_text('a: "say "hi" now"\n')
  check(unescaped == nil and unescaped_err ~= nil,
    'a double-quoted scalar with an unescaped quote inside is refused', unescaped_err)
  local lone, lone_err = schema._parse_yaml_text("a: 'it's'\n")
  check(lone == nil and lone_err ~= nil,
    'a single-quoted scalar with a lone quote inside is refused', lone_err)
  local escaped, escaped_err = schema._parse_yaml_text('a: "ok \\"x\\""\n')
  equal(escaped and escaped.a, 'ok "x"', 'an escaped quote inside a double-quoted scalar is kept')
  check(escaped_err == nil, 'an escaped quote gives no error', escaped_err)
  local doubled = schema._parse_yaml_text("a: 'it''s'\n")
  equal(doubled and doubled.a, "it's", 'a doubled quote inside a single-quoted scalar is one quote')
end

-- Pandoc reads `yes` and `no` as strings, as YAML 1.2 does, so the schema
-- reader keeps only `true` and `false` as words for a boolean.
do
  local descriptors = { flag = { type = 'boolean' } }
  local yes_valid = schema.validate({ flag = 'yes' }, descriptors)
  check(not yes_valid, 'the string `yes` is not a boolean')
  local true_valid, _, _, coerced = schema.validate({ flag = 'true' }, descriptors)
  check(true_valid and coerced and coerced.flag == true, 'the string `true` is the boolean true', coerced and tostring(coerced.flag))
end

-- YAML 1.2 reads a bare `yes` or `no` as a string, as Pandoc does, so a
-- boolean default written that way contradicts its own declaration.
do
  local parsed = schema._parse_yaml_text('a: yes\nb: no\nc: true\n')
  equal(parsed and type(parsed.a), 'string', 'a bare `yes` is a string')
  equal(parsed and type(parsed.b), 'string', 'a bare `no` is a string')
  equal(parsed and type(parsed.c), 'boolean', 'a bare `true` is a boolean')
  local loaded = schema._parse_yaml_text('flag:\n  type: boolean\n  default: yes\n')
  local valid = loaded and schema.validate({}, loaded, { unknown = 'ignore' })
  check(loaded ~= nil and not valid, 'a boolean default written as a bare `yes` is refused')
end

-- A boolean keyword written as `yes` or `no` is a fault of the schema, not a
-- value to guess at, and each fault is reported once, at its path.
do
  local function messages(list)
    return table.concat(util.sorted_messages(list or {}), ' | ')
  end
  local function faults(list, keyword)
    local count = 0
    for _, message in ipairs(util.sorted_messages(list or {})) do
      if message:find('"' .. keyword .. '"', 1, true) and message:find('write true or false', 1, true) then
        count = count + 1
      end
    end
    return count
  end

  local closed = schema._parse_yaml_text('obj:\n  type: object\n  additionalProperties: no\n  properties:\n    known:\n      type: integer\n')
  local _, closed_errors = schema.validate({ obj = { known = 1, extra = 2 } }, closed)
  check(faults(closed_errors, 'additionalProperties') == 1,
    '`additionalProperties: no` is reported as a fault of the schema', messages(closed_errors))

  local needed = schema._parse_yaml_text('name:\n  type: string\n  required: yes\n')
  local _, needed_errors = schema.validate({}, needed)
  equal(faults(needed_errors, 'required'), 1, '`required: yes` is reported as a fault of the schema')
  check(not messages(needed_errors):find('is required', 1, true),
    '`required: yes` does not make the option required', messages(needed_errors))

  local nested = schema._parse_yaml_text(
    'style:\n  type: object\n  properties:\n    tags:\n      type: array\n      uniqueItems: yes\n')
  local _, nested_errors = schema.validate({ style = { tags = { 'a', 'a' } } }, nested)
  check(faults(nested_errors, 'uniqueItems') == 1,
    'a fault under `properties` is reported once when its parent is present', messages(nested_errors))
end

do
  local valid, errors, warnings = schema.validate({ obj = { known = 1, extra = 2 } }, {
    obj = { type = 'object', additionalProperties = false, properties = { known = { type = 'integer' } } },
  })
  check(valid and #errors == 0, 'an undeclared key under `additionalProperties: false` is not an error')
  check(#warnings == 1 and tostring(warnings[1].message or warnings[1]):find('obj.extra', 1, true) ~= nil,
    'an undeclared key under `additionalProperties: false` is a warning that names it', warnings[1] and tostring(warnings[1].message))
end

do
  local emitted = {}
  local function collect(case)
    emitted[case.id] = case
  end
  local object = {
    type = 'object', additionalProperties = false, properties = { known = { type = 'integer' } },
  }
  local loaded = {
    options = {
      obj = { type = object.type, additionalProperties = false, properties = object.properties,
        examples = { { known = 1, extra = 2 } }, const = { known = 1, extra = 2 } },
    },
    cells = { typst = { options = { width = { type = 'not-a-type' } } } },
  }
  conformance.check_descriptors({ name = 'x' }, loaded, 'strict', collect)
  local example = emitted['conformance/example/x/options.obj/1/warning/1']
  check(example ~= nil and example.status == 'pass' and #example.diagnostics.warnings == 1,
    'an undeclared key in an example is reported as an advisory')
  local const = emitted['conformance/const/x/options.obj/warning/1']
  check(const ~= nil and #const.diagnostics.warnings == 1,
    'an undeclared key in a const is reported as an advisory')
  local cell = emitted['conformance/type/x/cells.typst.width']
  check(cell ~= nil and cell.status == 'fail' and cell.failure.reason == 'unknown-type',
    'a cell option descriptor is checked like any other descriptor')
end

do
  local emitted = {}
  local function collect(case)
    emitted[case.id] = case
  end
  conformance.check_descriptors({ name = 'x' }, {
    options = { flag = { type = 'boolean', required = 'yes', examples = { true } } },
    formats = { typst = { box = { type = 'object', properties = { inner = { type = 'string', required = 'no' } } } } },
  }, 'strict', collect)
  local top = emitted['conformance/keyword-value/x/options.flag/required']
  check(top ~= nil and top.status == 'fail' and top.failure.message:find('"required"', 1, true) ~= nil,
    'a boolean keyword that is neither true nor false fails conformance', top and top.failure.message)
  local nested = emitted['conformance/keyword-value/x/formats.typst.box.inner/required']
  check(nested ~= nil and nested.status == 'fail',
    'a keyword fault in a nested descriptor of another section fails conformance at its path')
  check(emitted['conformance/example/x/options.flag/1'] == nil,
    'an example is not blamed for a fault in its descriptor')

  local cases = {}
  conformance.check_descriptors({ name = 'x' }, {
    options = { tags = { type = 'array', required = 'yes', uniqueItems = 'yes' } },
    shortcodes = { foo = { arguments = { { name = 'path', type = 'string', required = 'yes' } } } },
  }, 'strict', function(case)
    cases[case.id] = case
  end)
  check(cases['conformance/keyword-value/x/options.tags/required'] ~= nil
    and cases['conformance/keyword-value/x/options.tags/uniqueItems'] ~= nil,
    'two keyword faults on one descriptor are two cases with their own id')
  local argument = cases['conformance/keyword-value/x/shortcodes.foo.arguments.path/required']
  check(argument ~= nil and argument.status == 'fail',
    'a keyword fault in a shortcode argument fails conformance')
end

io.stdout:write('# fixtures\n')

do
  local results = run_fixture('clean')
  check(results ~= nil, 'the clean fixture produces a result document')
  if results then
    equal(results.status, 'pass', 'the clean fixture passes every layer')
    check((results.summary.fail or 0) == 0, 'the clean fixture reports no failure',
      results.summary and results.summary.fail)
    local smoke = find_case(results, 'smoke/generated/')
    check(smoke ~= nil and smoke.status == 'pass',
      'the clean fixture generates and renders a smoke document')
  end
end

do
  local results = run_fixture('bad-default')
  local case = results and find_case(results, 'conformance/defaults/')
  check(case ~= nil and case.status == 'fail',
    'a default that its own descriptor rejects fails conformance')
  check(case ~= nil and case.failure.reason == 'defaults-invalid',
    'the failure names the defaults', case and case.failure.reason)
end

do
  local results = run_fixture('bad-quote', '--layer conformance')
  local case = results and find_case(results, 'conformance/schema/')
  check(case ~= nil and case.status == 'fail' and case.failure.reason == 'schema-unloadable',
    'a schema with an unescaped quote inside a quoted string fails conformance',
    case and case.failure and case.failure.message)
end

do
  local results = run_fixture('missing-file')
  local case = results and find_case(results, 'conformance/path/')
  check(case ~= nil and case.status == 'fail',
    'a contributed file that does not exist fails conformance')
  check(case ~= nil and case.failure.reason == 'missing-contributed-file',
    'the failure names the missing file', case and case.failure.reason)
end

do
  local results = run_fixture('v1-schema')
  local case = results and find_case(results, 'conformance/schema/')
  check(case ~= nil and case.status == 'skip',
    'a v1 schema is skipped rather than failed')
  check(case ~= nil and case.failure.reason == 'schema-v1-not-supported',
    'the skip names the v1 vocabulary', case and case.failure.reason)
end

do
  local results = run_fixture('no-schema')
  local case = results and find_case(results, 'conformance/schema/')
  check(case ~= nil and case.status == 'skip',
    'an extension with no schema is skipped rather than failed')
end

do
  -- Every catalogued extension belongs to somebody else, so a repository that
  -- declares nothing is not a repository doing something wrong.
  local results = run_fixture('clean', '--layer conformance')
  local case = results and find_case(results, 'conformance/vendored/')
  check(case ~= nil and case.status == 'skip',
    'an extension with no dependency manifest is skipped rather than failed')
  check(case ~= nil and case.failure.reason == 'no-dependency-manifest',
    'the skip names the missing manifest', case and case.failure.reason)
end

do
  local clean = run_fixture('vendored-clean', '--layer conformance')
  local declared = clean and find_case(clean, 'conformance/vendored/vend/example/sample.lua')
  check(declared ~= nil and declared.status == 'pass',
    'a vendored file that is present and matches its checksum passes')
  -- The whole result, not one case. A check that can never pass, or an
  -- exclusion that goes missing, adds a failure that no single-case assertion
  -- above would see.
  check(clean ~= nil and (clean.summary.fail or 0) == 0,
    'a conforming vendored extension reports no vendored failure',
    clean and clean.summary and clean.summary.fail)

  local missing = run_fixture('vendored-missing-file', '--layer conformance')
  local missing_case = missing and find_case(missing, 'conformance/vendored/vend/example/sample.lua')
  check(missing_case ~= nil and missing_case.status == 'fail',
    'a declared file the vendor directory does not hold fails')
  check(missing_case ~= nil and missing_case.failure.reason == 'vendored-file-missing',
    'the failure names the missing file', missing_case and missing_case.failure.reason)

  local edited = run_fixture('vendored-checksum', '--layer conformance')
  local edited_case = edited and find_case(edited, 'conformance/vendored/vend/example/sample.lua')
  check(edited_case ~= nil and edited_case.status == 'fail',
    'a vendored file edited after it was written fails its checksum')
  check(edited_case ~= nil and edited_case.failure.reason == 'vendored-checksum-mismatch',
    'the failure names the checksum', edited_case and edited_case.failure.reason)

  -- A declared entry that exists but cannot be hashed. "No tool is available"
  -- is a statement about the machine, and saying it about a file the machine
  -- can plainly see is both false and a pass where a failure belongs.
  local unreadable = run_fixture('vendored-checksum-unreadable', '--layer conformance')
  local unreadable_case = unreadable and find_case(unreadable, 'conformance/vendored/vend/example/sample.lua')
  check(unreadable_case ~= nil and unreadable_case.status == 'fail',
    'a declared entry that exists but cannot be hashed fails',
    unreadable_case and unreadable_case.status)
  check(unreadable_case ~= nil and unreadable_case.failure
    and unreadable_case.failure.reason == 'vendored-checksum-unreadable',
    'the failure names the unreadable entry rather than a missing tool',
    unreadable_case and unreadable_case.failure and unreadable_case.failure.reason)

  local orphan = run_fixture('vendored-orphan', '--layer conformance')
  local orphan_case = orphan and find_case(orphan, 'conformance/vendored/vend/example/extra.lua')
  check(orphan_case ~= nil and orphan_case.status == 'fail',
    'a file in the vendor directory that no entry declares fails')
  check(orphan_case ~= nil and orphan_case.failure.reason == 'vendored-undeclared',
    'the failure names the undeclared file', orphan_case and orphan_case.failure.reason)

  -- The per-source loop only ever lists the directories the manifest names,
  -- so a source copied in by hand is invisible to it. These two are the
  -- commonest shape of the habit the check exists to catch.
  local undeclared = run_fixture('vendored-undeclared-source', '--layer conformance')
  local source_case = undeclared and find_case(undeclared, 'conformance/vendored/vend/other')
  check(source_case ~= nil and source_case.status == 'fail',
    'a source directory the manifest does not declare fails')
  check(source_case ~= nil and source_case.failure.reason == 'vendored-undeclared',
    'the failure names the undeclared source', source_case and source_case.failure.reason)

  local loose_case = undeclared and find_case(undeclared, 'conformance/vendored/vend/stray.lua')
  check(loose_case ~= nil and loose_case.status == 'fail',
    'a loose file at the root of the vendor directory fails')
  check(loose_case ~= nil and loose_case.failure.reason == 'vendored-undeclared',
    'the failure names the loose file', loose_case and loose_case.failure.reason)
end

do
  -- A name the manifest does declare, written at `_vendor/<name>` as a file
  -- rather than a directory. The verdict is a failure either way, and telling
  -- the author it is "not a source the manifest declares" contradicts the
  -- manifest they are reading.
  local results = run_fixture('vendored-source-not-a-directory', '--layer conformance')
  local root_case = nil
  for _, entry in ipairs((results or {}).cases or {}) do
    if entry.id == 'conformance/vendored/vend/example' then
      root_case = entry
    end
  end
  check(root_case ~= nil and root_case.status == 'fail',
    'a declared source written as a file fails', root_case and root_case.status)
  check(root_case ~= nil and root_case.failure
    and root_case.failure.reason == 'vendored-source-not-a-directory',
    'the failure names the source that is not a directory',
    root_case and root_case.failure and root_case.failure.reason)
  check(root_case ~= nil and root_case.failure and root_case.failure.message
    and root_case.failure.message:find('is not a source the manifest declares', 1, true) == nil,
    'the failure does not deny that the manifest declares the source',
    root_case and root_case.failure and root_case.failure.message)
end

do
  -- The sweep runs over other people's repositories. A manifest written to a
  -- later version of the format is not their defect, and every copy of this
  -- framework already released would call it one.
  local results = run_fixture('vendored-future-version', '--layer conformance')
  local case = results and find_case(results, 'conformance/vendored/vend')
  check(case ~= nil and case.status == 'skip',
    'a manifest declaring a later format version is skipped rather than failed',
    case and case.status)
  check(case ~= nil and case.failure
    and case.failure.reason == 'dependency-schema-version-unknown',
    'the skip names the unknown format version',
    case and case.failure and case.failure.reason)
end

do
  -- `schema` is required, so a manifest that never declares it is malformed
  -- rather than written to a version this runner has not heard of. Skipping it
  -- takes every checksum, licence and orphan check for that extension with it.
  local missing = run_fixture('vendored-missing-version', '--layer conformance')
  local missing_case = missing and find_case(missing, 'conformance/vendored/vend')
  check(missing_case ~= nil and missing_case.status == 'fail',
    'a manifest that declares no format version fails rather than skipping',
    missing_case and missing_case.status)
  check(missing_case ~= nil and missing_case.failure
    and missing_case.failure.reason == 'dependencies-invalid',
    'the failure names the manifest rather than an unknown format version',
    missing_case and missing_case.failure and missing_case.failure.reason)

  -- `schema: "1"` beside the quoted `version: "1.0.0"` on the next line is an
  -- easy mistake. The validator coerces a quoted scalar toward its declared
  -- type, so this manifest does declare version 1, and every vendored check
  -- for it must still run. It used to be read as a version from the future.
  local quoted = run_fixture('vendored-quoted-version', '--layer conformance')
  local quoted_case = quoted and find_case(quoted, 'conformance/vendored/vend')
  check(quoted_case ~= nil and quoted_case.status == 'pass',
    'a format version written as a string is not read as a version from the future',
    quoted_case and quoted_case.status)
  local quoted_file = quoted and find_case(quoted, 'conformance/vendored/vend/example/sample.lua')
  check(quoted_file ~= nil and quoted_file.status == 'pass',
    'a format version written as a string still has its vendored files checked',
    quoted_file and quoted_file.status)
end

do
  -- `tonumber` reads `1e999` as `inf`. `inf` is not 1, so the future-version
  -- test used to take it as a version from the future and skip every
  -- checksum, licence and orphan check for the extension silently, instead of
  -- reporting the typo it is.
  local overflow = run_fixture('vendored-overflow-version', '--layer conformance')
  local overflow_case = overflow and find_case(overflow, 'conformance/vendored/vend')
  check(overflow_case ~= nil and overflow_case.status == 'fail',
    'a format version that overflows to infinity fails rather than skips',
    overflow_case and overflow_case.status)
  check(overflow_case ~= nil and overflow_case.failure
    and overflow_case.failure.reason == 'dependencies-invalid',
    'the failure names the manifest rather than an unknown format version',
    overflow_case and overflow_case.failure and overflow_case.failure.reason)
end

do
  local results = run_fixture('vendored-no-licence', '--layer conformance')
  local case = results and find_case(results, 'conformance/vendored/vend/example/source-licence')
  check(case ~= nil and case.status == 'fail',
    'a source whose licence is not shipped beside its files fails')
  check(case ~= nil and case.failure.reason == 'vendored-licence-missing',
    'the failure names the licence', case and case.failure.reason)

  -- Upstreams spell the file several ways and the format offers no way to say
  -- which. Every spelling used to cost two failures: the licence check and the
  -- orphan check.
  local spelling = run_fixture('vendored-licence-spelling', '--layer conformance')
  local spelling_case = spelling and find_case(spelling, 'conformance/vendored/vend/example/source-licence')
  check(spelling_case ~= nil and spelling_case.status == 'pass',
    'a licence shipped as `LICENSE.md` satisfies the licence check',
    spelling_case and spelling_case.status)
  check(spelling ~= nil and (spelling.summary.fail or 0) == 0,
    'a licence shipped as `LICENSE.md` is not reported as an undeclared file',
    spelling and spelling.summary and spelling.summary.fail)

  -- Upstreams also spell the file in lower case. The names used to be compared
  -- exactly, so `license` failed the licence check on a case-sensitive
  -- filesystem and passed on a case-insensitive one, and was reported as an
  -- undeclared file on both. The verdict belongs to the repository, not to the
  -- machine that reads it.
  local lower = run_fixture('vendored-licence-case', '--layer conformance')
  local lower_case = lower and find_case(lower, 'conformance/vendored/vend/example/source-licence')
  check(lower_case ~= nil and lower_case.status == 'pass',
    'a licence shipped as `license` satisfies the licence check',
    lower_case and lower_case.status)
  check(lower ~= nil and (lower.summary.fail or 0) == 0,
    'a licence shipped as `license` is not reported as an undeclared file',
    lower and lower.summary and lower.summary.fail)

  local runtime = run_fixture('vendored-pandoc-runtime', '--layer conformance')
  local runtime_case = runtime and find_case(runtime, '/runtime')
  check(runtime_case ~= nil and runtime_case.status == 'pass',
    'a runtime the vocabulary allows is an advisory rather than a failure')
  check(runtime_case ~= nil and #(runtime_case.diagnostics.warnings or {}) > 0,
    'the advisory carries the warning rather than losing it')
end

do
  -- `fetch` is a template for one file. Without `{file}` in it every file of
  -- the source resolves to the same URL, which is not a template at all.
  local results = run_fixture('vendored-fetch-template', '--layer conformance')
  local case = results and find_case(results, 'conformance/vendored/vend')
  check(case ~= nil and case.status == 'fail',
    'a fetch template that does not carry `{file}` is invalid', case and case.status)
  check(case ~= nil and case.failure and case.failure.reason == 'dependencies-invalid',
    'the failure names the manifest', case and case.failure and case.failure.reason)
end

do
  -- A digest pasted in upper case used to make the whole manifest invalid,
  -- which skips every per-file check for that extension.
  local results = run_fixture('vendored-checksum-case', '--layer conformance')
  local case = results and find_case(results, 'conformance/vendored/vend/example/sample.lua')
  check(case ~= nil and case.status == 'pass',
    'a checksum recorded in upper case matches the file', case and case.status)
  check(results ~= nil and (results.summary.fail or 0) == 0,
    'a checksum recorded in upper case leaves the manifest valid',
    results and results.summary and results.summary.fail)
end

do
  -- The result JSON is the contract the catalogue reads, and two cases sharing
  -- one id in it is a defect. A source's own licence case and a declared file
  -- named `licence` used to write the same id.
  local results = run_fixture('vendored-licence-collision', '--layer conformance')
  local duplicate = duplicate_id(results)
  check(results ~= nil and duplicate == nil,
    'no two cases share one id when a declared file is named `licence`', duplicate)

  local licence_case = results and find_case(results, 'conformance/vendored/vend/example/source-licence')
  check(licence_case ~= nil and licence_case.status == 'pass',
    'the source licence keeps its own case id', licence_case and licence_case.status)
end

do
  -- The validator warns about an unknown key in the top-level map only. The
  -- format is public and written by hand, so `runtimes:` for `runtime:` used
  -- to disable the runtime tripwire and say nothing at all.
  local results = run_fixture('vendored-unknown-key', '--layer conformance')
  local source_key = results and find_case(results, 'conformance/vendored/vend/example/unknown-key/homepage')
  check(source_key ~= nil and source_key.status == 'pass'
    and #((source_key.diagnostics or {}).warnings or {}) > 0,
    'an unrecognised key in a source is reported as an advisory',
    source_key and source_key.status)

  local file_key = results
    and find_case(results, 'conformance/vendored/vend/example/sample.lua/unknown-key/runtimes')
  check(file_key ~= nil and file_key.status == 'pass'
    and #((file_key.diagnostics or {}).warnings or {}) > 0,
    'an unrecognised key in a file entry is reported as an advisory',
    file_key and file_key.status)

  check(results ~= nil and (results.summary.fail or 0) == 0,
    'an unrecognised key is an advisory rather than a failure',
    results and results.summary and results.summary.fail)

  -- The fixture also carries `tag-prefix`, which the format declares.
  equal(outcome(results, 'conformance/vendored/vend/example/unknown-key/tag-prefix'), 'missing',
    'a key the descriptors declare is not reported as unrecognised')
end

do
  -- The runner keeps going when it cannot read its own descriptors, so the
  -- per-source loop is reached with nothing having validated the manifest. A
  -- Lua error there takes the JSON, the TAP and every other layer with it.
  local results, output = run_without_descriptors('vendored-invalid-source', 'dependencies-schema.yml')
  check(results ~= nil,
    'a manifest walked without descriptors still produces a result document', output)
  local case = results and find_case(results, 'conformance/vendored/vend/example/declaration')
  check(case ~= nil and case.status == 'fail',
    'a source that is not a source declaration fails rather than crashing the run',
    case and case.status)
  check(case ~= nil and case.failure and case.failure.reason == 'dependencies-invalid',
    'the failure names the source that is not a declaration',
    case and case.failure and case.failure.reason)
end

do
  -- `sources` that is not a map is reported after the manifest has already
  -- passed, so the guard needs an id of its own. Writing the manifest's own id
  -- puts one id on two cases in the document the catalogue reads.
  local results, output = run_without_descriptors('vendored-invalid-sources', 'dependencies-schema.yml')
  check(results ~= nil,
    'a manifest whose `sources` is not a map still produces a result document', output)
  local duplicate = duplicate_id(results)
  check(results ~= nil and duplicate == nil,
    'no two cases share one id when `sources` is not a map', duplicate)

  local case = results and find_case(results, 'conformance/vendored/vend/sources')
  check(case ~= nil and case.status == 'fail',
    '`sources` that is not a map fails under an id of its own',
    case and case.status)
  check(case ~= nil and case.failure and case.failure.reason == 'dependencies-invalid',
    'the failure names the manifest', case and case.failure and case.failure.reason)
end

do
  -- A file entry that is not a map used to reach `entry.sha256` and raise. A
  -- Lua error there takes the JSON, the TAP and every other layer with it.
  local results, output = run_without_descriptors('vendored-invalid-file-entry', 'dependencies-schema.yml')
  check(results ~= nil,
    'a file entry that is not a map still produces a result document', output)
  local case = results and find_case(results, 'conformance/vendored/vend/example/sample.lua')
  check(case ~= nil and case.status == 'fail',
    'a file entry that is not a map fails rather than crashing the run',
    case and case.status)
  check(case ~= nil and case.failure and case.failure.reason == 'dependencies-invalid',
    'the failure names the manifest rather than the checksum',
    case and case.failure and case.failure.reason)
  check(case ~= nil and case.failure and case.failure.message
    and case.failure.message:find('sample.lua', 1, true) ~= nil
    and case.failure.message:find('example', 1, true) ~= nil,
    'the failure names both the source and the file',
    case and case.failure and case.failure.message)

  -- The copy is the framework itself. A degraded run that does not take it
  -- away leaves a second copy of the extension in the working tree.
  check(not util.is_dir(DEGRADED),
    'a degraded run leaves no copy of the framework behind', DEGRADED)
end

do
  -- The framework is the format's first consumer. If its own manifest does not
  -- pass its own checks, the format is not usable by anyone.
  local results = run_self()
  local declared = results and find_case(results, 'conformance/vendored/extension-test/quarto-wizard/schema.lua')
  check(declared ~= nil and declared.status == 'pass',
    'the framework passes the dependency checks it ships')
  check(results ~= nil and (results.summary.fail or 0) == 0,
    'the framework itself reports no conformance failure',
    results and results.summary and results.summary.fail)
end

do
  local results = run_fixture('bad-pattern')
  local strict = results and find_case(results, 'conformance/pattern/')
  check(strict ~= nil and strict.status == 'fail',
    'a pattern the validator cannot compile fails under strict severity')

  local lenient = run_fixture('bad-pattern', '--severity lenient')
  local case = lenient and find_case(lenient, 'conformance/pattern/')
  check(case ~= nil and case.status == 'pass',
    'the same pattern is an advisory under lenient severity')
  check(case ~= nil and #(case.diagnostics.warnings or {}) > 0,
    'the advisory carries the warning rather than losing it')
end

do
  -- Pins the vendored validator to the published one. Each of these three
  -- passes against the copy this repository carried before, which accepted an
  -- escape with no Lua equivalent as the bare letter, anchored every branch of
  -- a top-level alternation, and read an empty string as no value at all. A
  -- stale copy passes every other check in this suite, so without these the
  -- vendored file could go backwards unnoticed.
  local escape = run_fixture('unsupported-escape', '--layer conformance')
  local escape_case = escape and find_case(escape, 'conformance/pattern/')
  check(escape_case ~= nil and escape_case.status == 'fail',
    'an escape the compiler cannot express fails rather than matching the bare letter')
  check(escape_case ~= nil and escape_case.failure.reason == 'pattern-uncompilable',
    'the escape failure reports an uncompilable pattern', escape_case and escape_case.failure.reason)
  -- The escape itself, not the wording around it. The reason is shared with
  -- every other pattern that does not compile, and the prose belongs to the
  -- vendored validator, which is free to reword it.
  check(escape_case ~= nil and escape_case.failure.message:find('\\B', 1, true) ~= nil,
    'the escape failure names the escape', escape_case and escape_case.failure.message)

  local alternation = run_fixture('anchored-alternation', '--layer conformance')
  local alternation_case = alternation and find_case(alternation, 'conformance/pattern/')
  check(alternation_case ~= nil and alternation_case.status == 'fail',
    'an anchor across a top-level alternation fails rather than anchoring every branch')
  check(alternation_case ~= nil and alternation_case.failure.reason == 'pattern-uncompilable',
    'the alternation failure reports an uncompilable pattern',
    alternation_case and alternation_case.failure.reason)

  local empty = run_fixture('empty-default', '--layer conformance')
  local empty_case = empty and find_case(empty, 'conformance/defaults/')
  check(empty_case ~= nil and empty_case.status == 'fail',
    'an empty string is a value, so a default of it is tested against `minLength`')
  check(empty_case ~= nil and empty_case.failure.reason == 'defaults-invalid',
    'the empty default failure names the defaults', empty_case and empty_case.failure.reason)
end

do
  -- The reason the render layer exists: Quarto reports an unresolved
  -- shortcode as a warning and still exits 0.
  local results = run_fixture('unresolved-shortcode')
  local case = results and find_case(results, 'render/document/')
  check(case ~= nil and case.status == 'fail',
    'an unresolved shortcode fails even though the render exits 0')
  check(case ~= nil and case.failure.reason == 'shortcode-not-found',
    'the failure names the unresolved shortcode', case and case.failure.reason)
end

do
  -- A document that sets `output-file` writes somewhere other than a file
  -- named after itself. Looking only for the latter finds nothing, and the
  -- layer that exists to read the output then asserts nothing while the run
  -- still reports a pass.
  local results = run_fixture('output-file')
  local case = results and find_case(results, 'render/document/')
  check(case ~= nil and case.status == 'pass',
    'a document that renames its output is rendered and checked',
    case and (case.status .. ' ' .. tostring(case.failure and case.failure.reason)))
end

do
  -- A project can name any output directory. Assuming `_output` reads a
  -- working render as having written nothing, which is now a failure rather
  -- than a skip, so the assumption would fail every such repository.
  local results = run_fixture('output-dir')
  local case = results and find_case(results, 'render/document/')
  check(case ~= nil and case.status == 'pass',
    'a project writing outside _output is rendered and checked',
    case and (case.status .. ' ' .. tostring(case.failure and case.failure.reason)))
end

do
  -- A book under the tests directory resolves extensions only inside itself,
  -- renders whole from any one chapter, and names its single-file output
  -- after its title. Each of the three read as a broken extension before the
  -- directory became one case.
  equal(log.output_created({
    { level = 'INFO', message = 'Output created: _book/index.html' },
    { level = 'INFO', message = 'Output created: _book/Fixture-Book.pdf  ' },
  }), '_book/Fixture-Book.pdf', 'the last Output created line names the output, without trailing space')
  equal(log.output_created({ { level = 'INFO', message = 'Output created:' } }), nil,
    'an Output created line with no path names nothing')

  -- The book fixture also renders to Typst, which Quarto 1.8 refuses for a
  -- book with a warning. Only the cases that the warning fails are left out.
  local _, quarto_version = util.capture('quarto --version')
  local typst_books = pandoc.types.Version(quarto_version:match('%d[%d%.]*')) >= pandoc.types.Version('1.9')
  local function typst_book_equal(actual, expected, description)
    if typst_books then
      equal(actual, expected, description)
    else
      io.stdout:write('skip ', description, ': this Quarto has no Typst books, which need 1.9\n')
    end
  end

  local book = util.join(FIXTURES, 'project-book', '_t', 'book')
  local results = run_fixture('project-book', '--layer render')
  typst_book_equal(outcome(results, 'render/book/html'), 'pass nil', 'an HTML book renders as one case')
  typst_book_equal(outcome(results, 'render/book/typst'), 'pass nil',
    'a Typst book is found by its titled PDF and its kept index.typ')
  equal(outcome(results, 'render/document/html'), 'pass nil', 'a document beside the project is a case of its own')
  local ids = {}
  for _, case in ipairs((results or {}).cases or {}) do
    ids[#ids + 1] = case.id
  end
  equal(table.concat(ids, ' '), 'render/book/html render/book/typst render/document/html render/site/html',
    'no chapter of the book is a case of its own')
  equal(outcome(results, 'render/site/html'), 'pass nil',
    'a project with no index.qmd is read through its first input document')
  local book_html = find_case(results, 'render/book/html')
  typst_book_equal(table.concat((book_html or {}).diagnostics and book_html.diagnostics.warnings or {}, '|'),
    '`chapter.qmd` sets `_quarto.tests`, which a project case does not read; move the block to `index.qmd`',
    'a block in another document of the project is named, because it is not read')

  local stage = require('stage')
  local kept = util.join(here, 'tests/_results/kept-project')
  util.remove_tree(kept)
  pandoc.system.make_directory(util.join(kept, '_extensions', 'other'), true)
  pandoc.system.make_directory(util.join(kept, '_extensions', 'local', 'present'), true)
  util.write_file(util.join(kept, '_extensions', 'other', '_extension.yml'), 'title: Other\n')
  stage.unstage(util.join(here, 'tests/_results/no-tests'), { kept })
  check(util.exists(util.join(kept, '_extensions', 'other', '_extension.yml'))
    and not util.exists(util.join(kept, '_extensions', 'local')),
    'unstaging a project removes only the staged copy, and keeps an extension the project ships')
  util.remove_tree(kept)

  local render = require('render')
  local _, outside = render.project_output({ absolute = '/tests/book' },
    { { level = 'INFO', message = 'Output created: ../../elsewhere/index.html' } })
  equal(outside, 'outside-project', 'a project output outside the project is not read')
  local function entries_of(suffix)
    local entries = {}
    for _, entry in ipairs((find_case(results, suffix) or {}).assertions or {}) do
      entries[#entries + 1] = entry.id .. ' ' .. entry.status
    end
    return table.concat(entries, '|')
  end
  typst_book_equal(entries_of('render/book/typst'), 'ensureTypstFileRegexMatches/match/1 pass|check/1 pass|check/2 pass|check/3 pass',
    'the index.qmd block and the project check both apply, and the check gets the project paths')
  typst_book_equal(entries_of('render/book/html'),
    'ensureFileRegexMatches/match/1 pass|fileExists/supportPath pass|check/1 pass|check/2 pass|check/3 pass',
    'a supportPath of a project is read from its lib-dir')
  check(not util.exists(util.join(book, '_extensions')), 'the copy staged into the book is removed with its directory')
  check(not util.exists(util.join(book, 'index.typ')), 'the kept index.typ of the book is removed')

  local _, _, stderr = run_stage('project-book', '--stage')
  check(stderr:find('skip book: a project renders as a whole', 1, true) ~= nil,
    '--stage leaves a project out of the q2 run', stderr)
  pandoc.system.make_directory(util.join(book, '_extensions', 'local', 'present'), true)
  run_stage('project-book', '--unstage')
  check(not util.exists(util.join(book, '_extensions')), '--unstage removes a copy staged into a project')
end

do
  -- The book above also renders to Typst, which needs Quarto 1.9. This one
  -- renders to HTML only, so a book is tested on the minimum of the runner too.
  local results = run_fixture('project-book-html', '--layer render')
  equal(outcome(results, 'render/book/html'), 'pass nil', 'an HTML book passes on every Quarto the runner supports')
  local entries = {}
  for _, entry in ipairs((find_case(results, 'render/book/html') or {}).assertions or {}) do
    entries[#entries + 1] = entry.id .. ' ' .. entry.status
  end
  equal(table.concat(entries, '|'),
    'ensureFileRegexMatches/match/1 pass|fileExists/supportPath pass|check pass',
    'its pattern, its supportPath and its check all run')
  check(not util.exists(util.join(FIXTURES, 'project-book-html', '_t', 'book', '_extensions')),
    'the copy staged into the HTML book is removed')
end

do
  -- An extension documents itself by showing its own syntax, and that reaches
  -- the output looking exactly like a shortcode that failed to expand. The
  -- scan has to tell the two apart, or every self-documenting extension fails.
  local render = require('render')
  local scratch = util.join(here, 'tests/_results/unexpanded')
  pcall(pandoc.system.make_directory, scratch, true)

  local quoted = util.join(scratch, 'quoted.html')
  util.write_file(quoted,
    '<p>Write it like this:</p><pre class="sourceCode"><code>{{&lt; demo icon &gt;}}</code></pre>')
  check(render.has_unexpanded(quoted) == false,
    'shortcode syntax quoted in a code block is not read as unexpanded')

  local inline = util.join(scratch, 'inline.md')
  util.write_file(inline, 'Write it as `{{< demo icon >}}` in your document.\n')
  check(render.has_unexpanded(inline) == false,
    'shortcode syntax in an inline code span is not read as unexpanded')

  local leaked = util.join(scratch, 'leaked.html')
  util.write_file(leaked, '<p>Here is the icon: {{&lt; demo icon &gt;}}</p>')
  check(render.has_unexpanded(leaked) == true,
    'a shortcode left in the body is still read as unexpanded')

  -- A PDF holds compressed streams, whose bytes can spell the marker by chance.
  local binary = util.join(scratch, 'binary.pdf')
  util.write_file(binary, '%PDF-1.7\nstream\n\x9c{{<\x01\nendstream\n')
  check(render.has_unexpanded(binary) == false,
    'the bytes of a binary output are not read as unexpanded shortcode text')

  util.remove_tree(scratch)
end

do
  -- The two ways `output_path` comes back empty mean different things, and the
  -- render layer grades them differently: nowhere to look is this harness's
  -- gap, nothing written is the extension's failure.
  local render = require('render')
  local document = { relative = 'absent.qmd', absolute = FIXTURES .. '/absent.qmd' }

  local path, reason = render.output_path(FIXTURES, document, 'html')
  check(path == nil and reason == 'output-not-found',
    'a known format with no output reports output-not-found', tostring(reason))

  path, reason = render.output_path(FIXTURES, document, 'some-unknown-format')
  check(path == nil and reason == 'unknown-suffix',
    'a format this harness cannot place reports unknown-suffix', tostring(reason))

  -- The reasons above only matter for the status they produce. Reporting a
  -- missing output as a skip is the defect this layer exists to remove, and
  -- nothing else in the suite would notice the mapping being flipped or
  -- dropped. The messages are asserted with the statuses, because a status
  -- alone would only restate the line it checks.
  local status, failure = render.grade_missing('unknown-suffix', 'some-unknown-format', nil)
  check(status == 'skip',
    'a format this harness cannot place is a skip', tostring(status))
  check(failure.message:find('does not know what file', 1, true) ~= nil,
    'the unplaceable message says the harness cannot look', tostring(failure.message))

  status, failure = render.grade_missing('output-not-found', 'html', '/tmp/render.log')
  check(status == 'fail',
    'a render that wrote no output is a failure, not a skip', tostring(status))
  check(failure.message:find('wrote no', 1, true) ~= nil,
    'the missing-output message says the render produced nothing', tostring(failure.message))
  check(failure.reason == 'output-not-found' and failure.log == '/tmp/render.log',
    'the failure carries the reason and the log it was given', tostring(failure.reason))

  -- The default branch, which no reason in the code reaches today. Only an
  -- unplaceable format may downgrade a case to a skip; a reason this harness
  -- has never seen must not.
  check(render.grade_missing('a-reason-nobody-has-written-yet', 'html', nil) == 'fail',
    'an unrecognised reason is a failure rather than a skip')

  -- The name and the directory come from Quarto, so they are pinned here
  -- rather than left to how the installed version happens to report them.
  local scratch = util.join(here, 'tests/_results/paths')
  pcall(pandoc.system.make_directory, util.join(scratch, 'elsewhere'), true)
  local placed = { relative = 'doc.qmd', absolute = util.join(scratch, 'doc.qmd') }

  util.write_file(util.join(scratch, 'renamed.html'), 'x')
  path = render.output_path(scratch, placed, 'html', 'renamed')
  check(path == util.join(scratch, 'renamed.html'),
    'a reported name without its suffix has one added', tostring(path))

  path = render.output_path(scratch, placed, 'html', 'renamed.html')
  check(path == util.join(scratch, 'renamed.html'),
    'a reported name carrying its suffix is used as it stands', tostring(path))

  path = render.output_path(scratch, placed, 'some-unknown-format', 'renamed.html')
  check(path == util.join(scratch, 'renamed.html'),
    'a format with no mapped suffix is placed by the name Quarto reports',
    tostring(path))

  util.write_file(util.join(scratch, 'elsewhere', 'doc.html'), 'x')
  os.remove(util.join(scratch, 'renamed.html'))
  path = render.output_path(scratch, placed, 'html', nil, 'elsewhere')
  check(path == util.join(scratch, 'elsewhere', 'doc.html'),
    'the output directory Quarto names is searched', tostring(path))

  -- A stale copy in any candidate would let a render that wrote nothing read
  -- as a pass, so the render clears every candidate rather than the first one
  -- that happens to exist.
  local candidates = render.output_candidates(scratch, placed, 'html', nil, 'elsewhere')
  check(candidates ~= nil and #candidates == 4,
    'every place a render could have written is offered for removal',
    candidates and tostring(#candidates))
  check(candidates ~= nil and util.contains(candidates, util.join(scratch, 'elsewhere', 'doc.html')),
    'the candidates include the directory Quarto names')
  check(candidates ~= nil and util.contains(candidates, util.join(scratch, '_site', 'doc.html')),
    'the candidates keep the defaults as a fallback')

  -- The directory and the name both come from the target repository's own
  -- configuration, and pandoc.path.join keeps a `..` as written. A target that
  -- declares `output-dir: ../x`, or reports an `output-file` carrying `../`,
  -- would otherwise steer the removal of stale output outside the tests
  -- directory.
  check(util.is_within(scratch, util.join(scratch, 'a', 'doc.html')),
    'a path under the root is within it')
  check(not util.is_within(scratch, util.join(scratch, '..', 'other', 'doc.html')),
    'a path that climbs out of the root is not within it')
  check(not util.is_within(scratch, scratch .. '-sibling'),
    'a sibling that shares the root as a prefix is not within it')
  check(util.is_within(scratch, util.join(scratch, 'a', '..', 'doc.html')),
    'a path that climbs and returns inside the root is within it')

  local outside = scratch .. '-outside'
  pcall(pandoc.system.make_directory, outside, true)
  local sentinel = util.join(outside, 'doc.html')
  util.write_file(sentinel, 'keep')

  local escaped, reason = render.output_candidates(scratch, placed, 'html', nil, '../paths-outside')
  check(escaped == nil and reason == 'outside-tests',
    'an output directory that climbs out of the tests directory is refused', tostring(reason))

  escaped, reason = render.output_candidates(scratch, placed, 'html', '../paths-outside/doc', nil)
  check(escaped == nil and reason == 'outside-tests',
    'an output file name that climbs out of the tests directory is refused', tostring(reason))

  local cleared
  cleared, reason = render.clear_stale_output(scratch, placed, 'html', nil, '../paths-outside')
  check(cleared == nil and reason == 'outside-tests',
    'clearing stale output reports a path outside the tests directory', tostring(reason))
  check(util.exists(sentinel),
    'a refused path leaves the file outside the tests directory in place')

  util.write_file(util.join(scratch, 'elsewhere', 'doc.html'), 'stale')
  cleared = render.clear_stale_output(scratch, placed, 'html', nil, 'elsewhere')
  check(cleared == true and not util.exists(util.join(scratch, 'elsewhere', 'doc.html')),
    'stale output inside the tests directory is still cleared')

  -- The refusal is judged inside the render of one case, before anything is
  -- rendered. It must come back as that case, failed, rather than raise and
  -- take the rest of the layer with it.
  local refused_case
  local refused_ok, refused_err = pcall(function()
    refused_case = render.render_one({
      tests = scratch,
      log_dir = scratch,
      settings = { timeout = 60 },
      document = placed,
      layer = 'render',
      output_files = {},
      output_dir = '../paths-outside',
    }, { name = 'html', policy = 'noErrors', assertions = {} })
  end)
  check(refused_ok, 'a refused output path does not raise', tostring(refused_err))
  check(refused_case ~= nil and refused_case.status == 'fail'
    and refused_case.failure.reason == 'outside-tests'
    and refused_case.target.format == 'html' and refused_case.id == 'render/doc/html',
    'a refused output path fails the case that asked for it',
    refused_case and tostring(refused_case.failure and refused_case.failure.reason))
  check(refused_case ~= nil and refused_case.failure.log == nil,
    'a refused case points at no log, because no render ran',
    refused_case and tostring(refused_case.failure.log))
  check(util.exists(sentinel),
    'the refused case removed nothing outside the tests directory')

  local status_outside, failure_outside = render.grade_missing('outside-tests', 'html', nil)
  check(status_outside == 'fail' and failure_outside.reason == 'outside-tests'
    and failure_outside.message:find('climbs out of the directory it is placed under', 1, true) ~= nil,
    'a refused path is a failure that names the directory it was held to', tostring(failure_outside.message))

  util.remove_tree(outside)
  util.remove_tree(scratch)
end

do
  -- The same fault one layer over. A digest that cannot be computed used to
  -- emit an advisory, which passes, so on a machine carrying neither hashing
  -- tool every digest case reported success without having looked, over the
  -- manifest contract the whole fleet run depends on.
  --
  -- `conformance` reads `util` through the loader this file already set up, so
  -- replacing the function here is the same instance the layer calls.
  local real_sha256 = util.sha256
  util.sha256 = function()
    return nil, 'no-tool'
  end
  local cases = {}
  local ok = pcall(conformance.run, {
    root = here,
    extension_dir = here .. '_extensions/extension-test',
    severity = 'strict',
  }, function(entry)
    cases[#cases + 1] = entry
  end)
  util.sha256 = real_sha256

  local unverifiable
  for _, entry in ipairs(cases) do
    if entry.failure and entry.failure.reason == 'vendored-checksum-unverifiable' then
      unverifiable = entry
    end
  end
  check(ok, 'the conformance layer runs with no hashing tool available')
  check(unverifiable ~= nil,
    'a digest that cannot be computed is reported, not passed over')
  check(unverifiable ~= nil and unverifiable.status == 'skip',
    'a digest that cannot be computed is a skip, never a pass',
    unverifiable and unverifiable.status)
end

do
  -- Without a project file the staged extension is not resolved, and every
  -- document then reports a shortcode that is not found. The harness knows it
  -- staged the extension itself, so it says what is missing instead.
  local results = run_fixture('no-project-file')
  local render_case = results and find_case(results, 'render/stage')
  check(render_case ~= nil and render_case.status == 'fail',
    'a tests directory with no project file fails the render layer')
  check(render_case ~= nil and render_case.failure.reason == 'no-project-file',
    'the failure names the missing project file',
    render_case and render_case.failure.reason)

  local smoke_case = results and find_case(results, 'smoke/stage')
  check(smoke_case ~= nil and smoke_case.failure
    and smoke_case.failure.reason == 'no-project-file',
    'the smoke layer reports the same missing project file',
    smoke_case and smoke_case.failure and smoke_case.failure.reason)

  local blamed = false
  for _, case in ipairs((results or {}).cases or {}) do
    if case.failure and case.failure.reason == 'shortcode-not-found' then
      blamed = true
    end
  end
  check(not blamed,
    'no case blames the extension for a shortcode the harness never resolved')
end

do
  -- quarto-cli exits 0 when the Lua code of an extension fails, so
  -- `shouldError` passes on an ERROR log line as well as on an exit code.
  local results = run_fixture('should-error', '--layer render')
  local lua_error = results and find_case(results, 'render/lua-error/html')
  check(lua_error ~= nil and lua_error.status == 'pass',
    'a shortcode that raises error() satisfies shouldError', lua_error and lua_error.status)
  check(lua_error ~= nil and #lua_error.assertions == 1 and lua_error.assertions[1].status == 'pass',
    'printsMessage runs under shouldError and finds the error')
  local missing = results and find_case(results, 'render/missing-bibliography/html')
  check(missing ~= nil and missing.status == 'pass',
    'a render that exits with an error code satisfies shouldError', missing and missing.status)
end

do
  -- Under `errors: strict`, `shouldError` needs a non-zero exit and no output
  -- file, so a render that only logs an error, or that stops after writing
  -- its output, no longer passes.
  local results = run_fixture('should-error-strict', '--layer render')
  equal(outcome(results, 'render/halt/html'), 'pass nil',
    'a render that exits 1 before it writes the output satisfies errors: strict')
  local halt = find_case(results, 'render/halt/html')
  check(halt ~= nil and #halt.assertions == 1 and halt.assertions[1].status == 'pass',
    'printsMessage still runs under errors: strict')
  equal(outcome(results, 'render/logged-error/html'), 'fail exit-zero',
    'an ERROR log line with exit 0 fails errors: strict')
  equal(outcome(results, 'render/output-written/html'), 'fail output-written',
    'a render that exits 1 after it writes the output fails errors: strict')
  local written = find_case(results, 'render/output-written/html')
  check(written ~= nil and written.failure ~= nil
    and written.failure.message:find('_output/output-written.html', 1, true) ~= nil,
    'the failure names the output file it found', written and written.failure.message)
  equal(outcome(results, 'render/not-should-error/html'), 'pass nil',
    'errors: strict has no effect on a format without shouldError')
end

do
  -- The log rule reads log lines, and the promoted warning still comes first,
  -- so the reason of an unresolved shortcode does not change.
  local results = run_fixture('unresolved-shortcode', '--layer render')
  local case = results and find_case(results, 'render/document/html')
  check(case ~= nil and case.failure and case.failure.stage == 'assert',
    'the promoted warning keeps its stage', case and case.failure and case.failure.stage)
  check(case ~= nil and #((case.diagnostics or {}).warnings or {}) > 0,
    'the warning line is recorded in the diagnostics')
end

do
  local results = run_fixture('vocabulary', '--layer render')
  equal(outcome(results, 'render/unknown-assertion/html'), 'fail unknown-assertion', 'an unknown key fails its format')
  equal(outcome(results, 'render/policy-conflict/html'), 'fail policy-conflict', 'two policy keys fail their format')
  local known = find_case(results, 'render/known-not-executed/html')
  check(known ~= nil and known.status == 'pass' and known.assertions[1].status == 'skip',
    'a known key the runner does not execute is a skip entry, and the case passes')
  check(known ~= nil and table.concat((known.diagnostics or {}).warnings or {}, '|')
    :find('ensureHtmlElements', 1, true) ~= nil,
    'an assertion that did not run is named in the case warnings')
  local rejected = find_case(results, 'render/q2-rejected-key/html')
  check(rejected ~= nil and rejected.assertions[1].warnings ~= nil,
    'a key q2 rejects carries a warning')
  equal(outcome(results, 'render/run-skip-os'), 'skip skipped', '`not_os` skips the document')
  local unknown_run = find_case(results, 'render/run-unknown-key/html')
  check(unknown_run ~= nil and unknown_run.status == 'pass'
    and table.concat((unknown_run.diagnostics or {}).warnings or {}, '|'):find('not-os', 1, true) ~= nil,
    'an unknown key under run is named in the case warnings, as q2 ignores it',
    unknown_run and unknown_run.status)
  local both = find_case(results, 'render/run-unknown-key-bad-assertion/html')
  check(both ~= nil and both.status == 'fail'
    and table.concat((both.diagnostics or {}).warnings or {}, '|'):find('not-os', 1, true) ~= nil,
    'a format that fails on its keys still names the unknown run keys', both and both.status)
  local unknown_skipped = find_case(results, 'render/run-unknown-key-skipped')
  check(unknown_skipped ~= nil and unknown_skipped.status == 'skip'
    and table.concat((unknown_skipped.diagnostics or {}).warnings or {}, '|'):find('not-os', 1, true) ~= nil,
    'a skipped document still names its unknown run keys', unknown_skipped and unknown_skipped.status)
  equal(outcome(results, 'render/options-invalid'), 'fail options-invalid', 'an invalid timeout fails the document')
  equal(outcome(results, 'render/no-format-keys/html'), 'pass nil', 'a document with no format keys renders every format')
  equal(outcome(results, 'render/empty-format-value/html'), 'pass nil', 'an empty format value renders under the default rule')
  equal(outcome(results, 'render/format-not-in-front-matter/docx'), 'pass nil',
    'a format key that the format key does not name renders with --to, and its output is found')
  equal(outcome(results, 'render/prints-warn-without-noerrors/html'), 'fail shortcode-not-found',
    'an expected warning without noErrors still fails, here on the promoted warning first')
  check(duplicate_id(results) == nil, 'no two cases of the vocabulary fixture share an id')

  local project = run_fixture('project-tests-keys', '--layer render')
  local config = find_case(project, 'render/_config')
  equal(config and (config.status .. ' ' .. tostring(config.failure and config.failure.reason)) or 'missing',
    'fail project-tests-keys', 'a project file that sets `run.skip` fails `render/_config`')

  -- A key with no value is merged into every document by Quarto, but the
  -- vendored YAML reader drops it, so the guard reads what Quarto resolved.
  local null_key = run_fixture('project-null-key', '--layer render')
  local null_config = find_case(null_key, 'render/_config')
  equal(null_config and (null_config.status .. ' ' .. tostring(null_config.failure and null_config.failure.reason))
    or 'missing', 'fail project-tests-keys', 'a project file with an empty format key fails `render/_config`')

  -- `run.extension-test` in the project file reaches each document only
  -- through the merge that `quarto inspect` does, so the merge is checked.
  -- Absolute, because `cli.inspect` changes into the directory first, and
  -- the suite can be started with a relative path.
  local defaults_dir = util.absolute(util.join(FIXTURES, 'project-defaults', '_t'))
  local merged = cli.inspect(util.join(defaults_dir, 'document.qmd'), defaults_dir)
  local merged_spec = merged and frontmatter.spec(merged.tests)
  local merged_settings = merged_spec and frontmatter.options(merged_spec.run,
    schema.load_schema(here .. '_extensions/extension-test/test-schema.yml').options, 'document')
  equal(merged_settings and merged_settings.timeout, 120,
    'a project-level run.extension-test option reaches the document')

  if util.timeout_command() then
    local slow = run_fixture('slow', '--layer render')
    local stalled = find_case(slow, 'render/document/html')
    check(stalled ~= nil and stalled.failure and stalled.failure.reason == 'timeout'
      and stalled.failure.stage == 'render' and stalled.failure.message == 'the render exceeded 1 seconds',
      'a render that exceeds its timeout fails with `timeout`, and the message has no decimal part',
      stalled and stalled.failure and (stalled.failure.reason .. ' ' .. tostring(stalled.failure.message)))
  else
    io.stdout:write('skip a render that exceeds its timeout: neither timeout nor gtimeout is available\n')
  end
end

do
  -- A `.typ` file already beside a document is not what the render kept.
  -- Quarto itself writes and removes `<stem>.typ` during a Typst render, so
  -- the file is created here, before the run, rather than committed.
  util.write_file(util.join(FIXTURES, 'assertions', '_t', 'handwritten.typ'), 'here\n')
  util.write_file(util.join(FIXTURES, 'assertions', '_t', 'typst-under-html.typ'), 'here\n')
  local results = run_fixture('assertions', '--layer render')
  os.remove(util.join(FIXTURES, 'assertions', '_t', 'handwritten.typ'))
  os.remove(util.join(FIXTURES, 'assertions', '_t', 'typst-under-html.typ'))
  for _, format in ipairs({ 'html', 'typst', 'docx' }) do
    local pass = find_case(results, 'render/assert-pass/' .. format)
    check(pass ~= nil and pass.status == 'pass',
      'the passing assertions pass in ' .. format,
      pass and (pass.status .. ' ' .. tostring(pass.failure and pass.failure.message)))
    local fail = find_case(results, 'render/assert-fail/' .. format)
    check(fail ~= nil and fail.status == 'fail' and fail.failure.reason == 'assertion-failed'
      and fail.failure.stage == 'assert',
      'the failing assertions fail in ' .. format,
      fail and (fail.status .. ' ' .. tostring(fail.failure and fail.failure.reason)))
  end
  local typst_pass = find_case(results, 'render/assert-pass/typst')
  check(typst_pass ~= nil and typst_pass.assertions[1].id == 'ensureTypstFileRegexMatches/match/1',
    'the Typst entries carry their ids')
  check(not util.exists(util.join(FIXTURES, 'assertions', '_t', 'assert-pass.typ')),
    'no kept Typst file stays behind')
  check(not util.exists(util.join(FIXTURES, 'assertions', '_t', 'keep-typ-only.typ')),
    'a kept Typst file is removed even when no assertion reads it')
  local under_html = find_case(results, 'render/typst-under-html/html')
  check(under_html ~= nil and under_html.status == 'fail'
    and under_html.assertions[1].message:find('typst', 1, true) ~= nil,
    'a Typst assertion under another format fails rather than reading a .typ file it did not make',
    under_html and (under_html.status .. ' ' .. tostring(under_html.failure and under_html.failure.message)))
  local html_fail = find_case(results, 'render/assert-fail/html')
  check(html_fail ~= nil and html_fail.failure.message:find('2 of 2 assertions failed', 1, true) ~= nil,
    'every assertion is evaluated, and the message gives the count',
    html_fail and html_fail.failure.message)
  local printed = find_case(results, 'render/prints-message/html')
  check(printed ~= nil and printed.status == 'pass' and #printed.assertions == 2,
    'printsMessage finds an INFO line and the absence of an ERROR line',
    printed and (printed.status .. ' ' .. tostring(printed.failure and printed.failure.message)))
  local handwritten = find_case(results, 'render/handwritten/typst')
  check(handwritten ~= nil and handwritten.status == 'fail'
    and handwritten.assertions[1].message:find('already existed', 1, true) ~= nil,
    'a .typ file that existed before the render is not read as the kept file',
    handwritten and (handwritten.status .. ' ' .. tostring(handwritten.failure and handwritten.failure.message)))
  local known_case = find_case(results, 'render/assert-pass/docx')
  check(known_case ~= nil and table.concat((known_case.diagnostics or {}).warnings or {}, '|')
    :find('q2 call test fails a document with ensureDocxRegexMatches', 1, true) ~= nil,
    'the q2 warning of an assertion entry reaches the case diagnostics')
  local files = find_case(results, 'render/file-exists/html')
  check(files ~= nil and files.status == 'pass',
    'fileExists finds the output and a file in its support directory',
    files and (files.status .. ' ' .. tostring(files.failure and files.failure.message)))
  local directories = find_case(results, 'render/file-exists-directory/html')
  local refused = 0
  for _, entry in ipairs(directories and directories.assertions or {}) do
    if entry.status == 'fail' and (entry.message or ''):find('not a regular file', 1, true) then
      refused = refused + 1
    end
  end
  check(directories ~= nil and directories.status == 'fail' and refused == 2,
    'fileExists fails when outputPath or supportPath names a directory',
    directories and (directories.status .. ' ' .. tostring(directories.failure and directories.failure.message)))
end

do
  -- A format that `quarto inspect` does not report is written under the
  -- document's top-level `output-file`, never under a name set inside one
  -- format block. `quarto inspect` reports both the same way, so the
  -- document's own front matter is read.
  local render = require('render')
  local scratch = util.join(here, 'tests/_results/output-file')
  util.write_file(util.join(scratch, 'top.qmd'), '---\ntitle: T\noutput-file: elsewhere\nformat: html\n---\n\nBody.\n')
  util.write_file(util.join(scratch, 'block.qmd'),
    '---\ntitle: B\nformat:\n  html:\n    output-file: custom.html\n---\n\nBody.\n')
  util.write_file(util.join(scratch, 'plain.qmd'), '---\ntitle: P\n---\n\nBody.\n')
  equal(render.fallback_output_file(util.join(scratch, 'top.qmd')), 'elsewhere',
    'a top-level output-file names an unreported format')
  equal(render.fallback_output_file(util.join(scratch, 'block.qmd')), nil,
    'an output-file inside one format block does not name the others')
  equal(render.fallback_output_file(util.join(scratch, 'plain.qmd')), nil,
    'with no top-level output-file, the output name is left to the format suffix')
  util.remove_tree(scratch)

  -- A package that `npm ci` installs under the tests directory holds
  -- `.qmd` files that are not test documents.
  local packages = util.join(here, 'tests/_results/node-modules')
  util.write_file(util.join(packages, 'a.qmd'), '---\ntitle: A\n---\n\nBody.\n')
  util.write_file(util.join(packages, 'node_modules/pkg/readme.qmd'), '---\ntitle: R\n---\n\nBody.\n')
  util.write_file(util.join(packages, 'sub/node_modules/pkg/readme.qmd'), '---\ntitle: R\n---\n\nBody.\n')
  local found = {}
  for _, document in ipairs(render.discover(packages, packages)) do
    found[#found + 1] = document.relative
  end
  equal(table.concat(found, '|'), 'a.qmd', 'node_modules directories are not searched for test documents')
  util.remove_tree(packages)

  -- A project inspect that fails cannot check the project keys, and says so.
  local config_case = render.project_check(util.join(here, 'tests/_results/no-such-project'))
  check(config_case ~= nil and config_case.id == 'render/_config' and config_case.status == 'skip'
    and config_case.failure.reason == 'project-inspect-failed',
    'a failed project inspect is reported as a skip, not passed over',
    config_case and (config_case.status .. ' ' .. tostring(config_case.failure and config_case.failure.reason)))
end

do
  -- The log rule judges what Quarto logged, never a note the runner adds,
  -- such as the one for an incomplete log record.
  local render = require('render')
  equal(render.log_failure('noErrorsOrWarnings', {}, {}), nil, 'a clean log passes the default rule')
  equal(select(1, render.log_failure('noErrorsOrWarnings', {}, { 'w' })), 'warning-logged',
    'a logged warning fails the default rule')
  equal(render.log_failure('noErrors', {}, { 'w' }), nil, 'noErrors allows a logged warning')
  equal(select(1, render.log_failure('noErrors', { 'e' }, {})), 'error-logged', 'noErrors fails on a logged error')
end

do
  -- The default rule fails on a warning from `quarto.log.warning`, which
  -- quarto-cli writes as an INFO record with a `(W)` marker. `noErrors`
  -- allows it, and `printsMessage` finds it without the marker.
  local split = find_case(run_fixture('split-warning', '--layer render'), 'render/split/html')
  local split_log = split and split.failure and util.read_file(split.failure.log or '') or ''
  check(split_log:find('"msg":"(W)"', 1, true) ~= nil,
    'the split-warning fixture still puts the bare `(W)` marker in a record of its own', split_log:sub(1, 400))
  check(split ~= nil and split.status == 'fail' and split.failure.reason == 'warning-logged'
    and table.concat(split.diagnostics.warnings or {}, '|'):find('split: on purpose', 1, true) ~= nil,
    'a warning whose marker and text reach the log in separate records still fails the default rule',
    split and (split.status .. ' ' .. tostring(split.failure and split.failure.reason)))

  local results = run_fixture('warnings', '--layer render')
  local default = find_case(results, 'render/default-rule/html')
  check(default ~= nil and default.status == 'fail' and default.failure.reason == 'warning-logged'
    and default.failure.stage == 'log',
    'the default rule fails on a warning from quarto.log.warning',
    default and (default.status .. ' ' .. tostring(default.failure and default.failure.reason)))
  local allowed = find_case(results, 'render/warning-allowed/html')
  check(allowed ~= nil and allowed.status == 'pass' and allowed.assertions[1].status == 'pass',
    'noErrors allows the warning, and printsMessage finds it',
    allowed and (allowed.status .. ' ' .. tostring(allowed.failure and allowed.failure.message)))
  equal(outcome(results, 'render/count-matched/html'), 'pass nil', 'count 1 matches the one warning')
  equal(outcome(results, 'render/count-mismatch/html'), 'fail assertion-failed', 'count 2 fails on one warning')
  equal(outcome(results, 'render/missing-warning/html'), 'fail assertion-failed', 'an expected warning that is absent fails')
  equal(outcome(results, 'render/exhaustive-unexpected/html'), 'fail unexpected-warning',
    'exhaustive fails on a warning no entry expects')
  local refused = find_case(results, 'render/exhaustive-refused/html')
  check(refused ~= nil and refused.failure ~= nil and refused.failure.reason == 'unexpected-warning'
    and refused.failure.message:find('pattern-unsupported', 1, true) ~= nil,
    'an unexpected warning names the entry whose pattern the runner refuses',
    refused and refused.failure and refused.failure.message)
  local stray = find_case(results, 'render/exhaustive-unexpected/html')
  check(stray ~= nil and stray.failure ~= nil and stray.failure.stage == 'log'
    and stray.failure.message == 'warns: on purpose',
    'the unexpected warning is the message of the failure', stray and stray.failure and stray.failure.message)
  equal(outcome(results, 'render/exhaustive-without-noerrors'), 'fail options-invalid',
    'exhaustive without a noErrors format is invalid')
  local invalid = find_case(results, 'render/exhaustive-without-noerrors')
  check(invalid ~= nil and invalid.failure ~= nil and invalid.failure.message:find('noErrors', 1, true) ~= nil,
    'the options-invalid message names noErrors', invalid and invalid.failure and invalid.failure.message)
  equal(outcome(results, 'render/exhaustive-mixed/html'), 'pass nil', 'exhaustive holds the expected warning on html')
  equal(outcome(results, 'render/exhaustive-mixed/gfm'), 'fail unexpected-warning',
    'exhaustive applies to every noErrors format of the document')
  equal(outcome(results, 'render/exhaustive-mixed/commonmark'), 'fail warning-logged',
    'a format under the default rule ignores exhaustive')

  -- The demo document is documentation, not a test, so it allows warnings
  -- as the generated smoke documents do.
  local demo = run_fixture('demo-warns', '--layer render')
  local demo_case = find_case(demo, 'render/example/html')
  check(demo_case ~= nil and demo_case.status == 'pass'
    and #((demo_case.diagnostics or {}).warnings or {}) > 0,
    'a demo document that logs a warning passes, and the warning is recorded',
    demo_case and (demo_case.status .. ' ' .. tostring(demo_case.failure and demo_case.failure.reason)))
  local demo_exhaustive = run_fixture('demo-exhaustive', '--layer render')
  equal(outcome(demo_exhaustive, 'render/example/html'), 'pass nil',
    'a demo document ignores warnings: exhaustive')

  -- Generated documents carry no policy, and the generator makes inputs a
  -- careful extension warns about, so the smoke layer renders under
  -- `noErrors` and keeps the warning in the diagnostics.
  local smoke = run_fixture('warnings', '--layer smoke')
  local generated = find_case(smoke, 'smoke/generated/')
  check(generated ~= nil and generated.status == 'pass'
    and #((generated.diagnostics or {}).warnings or {}) > 0,
    'a generated document that logs a warning passes, and the warning is recorded',
    generated and (generated.status .. ' ' .. tostring(generated.failure and generated.failure.reason)))

  -- A project default of `warnings: exhaustive` holds the authored
  -- documents, and the generated documents keep the smoke rule.
  local exhaustive = run_fixture('exhaustive-default', '--layer render --layer smoke')
  local authored = find_case(exhaustive, 'render/stray/html')
  check(authored ~= nil and authored.status == 'fail' and authored.failure.reason == 'unexpected-warning',
    'a project default of exhaustive applies to an authored document',
    authored and (authored.status .. ' ' .. tostring(authored.failure and authored.failure.reason)))
  local smoke_exhaustive = find_case(exhaustive, 'smoke/generated/')
  check(smoke_exhaustive ~= nil and smoke_exhaustive.status == 'pass',
    'a project default of exhaustive does not apply to a generated document',
    smoke_exhaustive and (smoke_exhaustive.status .. ' '
      .. tostring(smoke_exhaustive.failure and smoke_exhaustive.failure.reason)))
end

do
  local results = run_fixture('check', '--layer render')
  local function check_entries(suffix)
    local case = find_case(results, suffix)
    local parts = {}
    for _, entry in ipairs((case or {}).assertions or {}) do
      if entry.kind == 'check' then
        parts[#parts + 1] = entry.id .. ' ' .. entry.status
      end
    end
    return table.concat(parts, '|')
  end

  equal(outcome(results, 'render/check-pass/html'), 'pass nil', 'a check whose TAP lines all pass passes')
  equal(check_entries('render/check-pass/html'), 'check/1 pass|check/2 skip|check/3 skip',
    'each TAP line of the check is an entry of the case')

  equal(outcome(results, 'render/check-fail-exit/html'), 'fail check-failed', 'a failing exit fails the case')
  local exit_fail = find_case(results, 'render/check-fail-exit/html')
  check(exit_fail ~= nil and exit_fail.failure.stage == 'check' and exit_fail.failure.message == 'browser missing'
    and tostring(exit_fail.failure.log):match('%.check%.log$') ~= nil,
    'the failure has stage check, the last line of standard error, and the check log',
    exit_fail and (tostring(exit_fail.failure.message) .. ' ' .. tostring(exit_fail.failure.log)))
  check(exit_fail ~= nil and (util.read_file(exit_fail.failure.log) or ''):find('browser missing', 1, true) ~= nil,
    'the check log holds the standard error of the command')

  equal(outcome(results, 'render/check-notok-exit0/html'), 'fail check-failed', 'a not ok line fails the case with exit 0')
  local not_ok = find_case(results, 'render/check-notok-exit0/html')
  equal(not_ok and not_ok.failure.message, 'slide count', 'the first not ok description is the message')

  equal(outcome(results, 'render/check-stderr-notok/html'), 'pass nil', 'a not ok line on standard error is not TAP')
  equal(check_entries('render/check-stderr-notok/html'), 'check pass', 'without TAP, one entry records the exit code')

  equal(outcome(results, 'render/check-skip-77/html'), 'pass nil', 'exit 77 does not change the status of the case')
  equal(check_entries('render/check-skip-77/html'), 'check skip', 'exit 77 is one skip entry')

  local env = find_case(results, 'render/check-env/html')
  check(env ~= nil and env.status == 'pass' and check_entries('render/check-env/html'):find('fail', 1, true) == nil,
    'the check gets the input, the output, the format, and the case id',
    env and (env.status .. ' ' .. tostring(env.failure and env.failure.message)))

  equal(outcome(results, 'render/check-after-failure/html'), 'fail assertion-failed',
    'a failed assertion comes before the check')
  equal(check_entries('render/check-after-failure/html'), '', 'the check does not run once the case has failed')
  equal(outcome(results, 'render/check-should-error/html'), 'pass nil', 'shouldError still passes with a failing check')
  equal(check_entries('render/check-should-error/html'), '', 'the check does not run under shouldError')

  equal(results and results.tier, 'check', 'tier is check when a check ran')

  local default = run_fixture('check-default', '--layer render --layer smoke')
  equal(outcome(default, 'render/authored/html'), 'fail check-failed', 'a project default check runs on an authored document')
  local generated = find_case(default, 'smoke/generated/')
  check(generated ~= nil and generated.status == 'pass' and check_entries('smoke/generated/') == '',
    'a project default check does not run on a generated document',
    generated and (generated.status .. ' ' .. tostring(generated.failure and generated.failure.reason)))

  equal(util.timed_out(137, 20, 20 + util.TIMEOUT_GRACE), true, 'exit 137 after the limit and the grace period is a timeout')
  equal(util.timed_out(137, 20, 3), false, 'exit 137 before the time limit is not a timeout')
  equal(util.timed_out(137, 1, 1), false,
    'exit 137 within the grace period is not a timeout, since a SIGKILL from the limit cannot come sooner')
  equal(util.timed_out(137, nil, 30), false, 'exit 137 with no time limit is not a timeout')
  equal(util.timed_out(1, 20, 30), false, 'exit 1 under a time limit is not a timeout')

  if util.timeout_command() then
    equal(util.timeout_prefix(20), string.format('%s -k %d 20 ', util.timeout_command(), util.TIMEOUT_GRACE),
      'the time limit prefix kills the command 10 seconds after it sends SIGTERM')
    local started = os.time()
    local stalled = run_fixture('check-timeout', '--layer render')
    local elapsed = os.time() - started
    local case = find_case(stalled, 'render/stall/gfm')
    check(case ~= nil and case.failure ~= nil and case.failure.stage == 'check' and case.failure.reason == 'timeout'
      and case.failure.message == 'the check exceeded 20 seconds',
      'a check that exceeds its timeout fails with stage check and reason timeout, and the message has no decimal part',
      case and (case.status .. ' ' .. tostring(case.failure and case.failure.reason)
        .. ' ' .. tostring(case.failure and case.failure.message)))
    local ignored = find_case(stalled, 'render/ignore-term/gfm')
    local ignored_log = ignored and ignored.failure and util.read_file(ignored.failure.log or '') or ''
    check(ignored ~= nil and ignored.failure ~= nil and ignored.failure.stage == 'check'
      and ignored.failure.reason == 'timeout' and ignored.failure.message == 'the check exceeded 5 seconds'
      and ignored_log:find('\nexit 137\n', 1, true) ~= nil and elapsed < 120,
      'a check that ignores SIGTERM is killed after the grace period and fails as a timeout',
      string.format('%s in %d seconds', ignored and (ignored.status .. ' ' .. tostring(ignored.failure
        and ignored.failure.reason)) or 'missing', elapsed))
  else
    io.stdout:write('skip a check that exceeds its timeout: neither timeout nor gtimeout is available\n')
  end
end

do
  -- A generated document names its formats in `format`, which is all the
  -- render layer needs. A leftover `test:` key would be ordinary metadata
  -- now, and a sign that the generator still writes the old block.
  -- A GitHub Actions run with debug logging sets both variables, and Quarto
  -- then writes DEBUG lines to standard error.
  local results = run_fixture('clean', '--layer smoke --keep-generated', 'GITHUB_ACTIONS=true RUNNER_DEBUG=1 ')
  local smoke = results and find_case(results, 'smoke/generated/')
  check(smoke ~= nil and smoke.status == 'pass',
    'a document is inspected when Quarto writes debug lines to standard error',
    smoke and smoke.failure and smoke.failure.message)
  local version = results and results.quarto and results.quarto.version
  check(type(version) == 'string' and version:match('^%d') ~= nil and not version:find('\n', 1, true),
    'the Quarto version is one version string when Quarto writes debug lines', version)
  local generated = util.join(FIXTURES, 'clean', '_t', 'generated')
  local names = util.list_dir(generated)
  local found_test_key = false
  for _, name in ipairs(names) do
    local text = util.read_file(util.join(generated, name)) or ''
    if text:find('\ntest:', 1, true) then
      found_test_key = true
    end
  end
  check(results ~= nil and #names > 0 and not found_test_key, 'generated documents carry no `test:` key',
    tostring(#names) .. ' generated')
  util.remove_tree(generated)
end

-- The render of `q2-selection`, which the comparison with q2 reads again.
local selection_results

do
  local tests = util.absolute(util.join(FIXTURES, 'q2-selection', '_t'))
  local staged = util.join(tests, '_extensions', 'local', 'present', '_extension.yml')
  util.remove_tree(util.join(tests, '_extensions'))

  local code, stdout, stderr = run_stage('q2-selection', '--stage')
  equal(code, 0, '--stage exits 0')
  equal(stdout, util.join(tests, 'included-typst.qmd') .. '\n' .. util.join(tests, 'included.qmd') .. '\n'
    .. util.join(tests, 'should-error.qmd') .. '\n'
    .. util.join(tests, 'sub', 'nested.qmd') .. '\n',
    '--stage writes the absolute path of each selected document, and nothing else')
  check(util.exists(staged), '--stage leaves the extension staged')
  for _, line in ipairs({
    'skip excluded-docx.qmd: `docx.ensureDocxRegexMatches` is a key that q2 call test rejects',
    'skip excluded-exhaustive.qmd: `warnings: exhaustive` is a rule of this runner only',
    'skip excluded-no-format-keys.qmd: no format keys, so q2 call test skips it',
    'skip excluded-options.qmd: `run.extension-test` does not validate:',
    'skip excluded-prints.qmd: `html.printsMessage` matches the quarto-cli log, and q2 matches its own diagnostics',
    'skip excluded-unknown.qmd: `html.ensureNothing` is a key that q2 call test rejects',
    'skip excluded-check.qmd: nothing that q2 can judge',
    'skip excluded-empty-q2.qmd: `run.extension-test` does not validate:',
    'skip excluded-nothing.qmd: nothing that q2 can judge',
    'skip excluded-nothing-marked.qmd: nothing that q2 can judge',
    'skip excluded-prints-marked.qmd: `html.printsMessage` matches',
    'marked marked.qmd: a stale mark, example/q2#1',
    'marked marked-fails.qmd: q2 cannot do this yet',
    '4 of 17 documents go to q2',
  }) do
    check(stderr:find(line, 1, true) ~= nil, '--stage reports on standard error: ' .. line, stderr)
  end
  check(stderr:find('_draft', 1, true) == nil, 'a document that discovery ignores is not reported')

  local marks = util.join(here .. 'tests/_results', 'q2-marked.txt')
  os.remove(marks)
  local again_code, again = run_stage('q2-selection', '--stage --q2-marked ' .. util.shell_quote(marks))
  check(again_code == 0 and again == stdout and not util.exists(util.join(tests, '_extensions', 'local', 'present', 'present')),
    'a second --stage with --q2-marked gives the same list and does not nest the staged copy')
  equal(util.read_file(marks),
    util.join(tests, 'marked-fails.qmd') .. '\tq2 cannot do this yet\n'
    .. util.join(tests, 'marked.qmd') .. '\ta stale mark, example/q2#1\n',
    '--q2-marked writes each marked document and its reason, and nothing else')
  equal(run_stage('q2-selection', '--q2-marked ' .. util.shell_quote(marks)), 2, '--q2-marked without --stage is refused')
  equal(run_stage('q2-selection', '--stage --q2-marked'), 2, '--q2-marked without a file is refused')

  selection_results = run_fixture('q2-selection', '--layer render')
  local rendered = selection_results
  equal(outcome(rendered, 'marked/html'), 'pass nil', 'the Quarto 1 render of a marked document still runs')
  equal(outcome(rendered, 'should-error/html'), 'pass nil', 'a shouldError document passes on Quarto 1')
  equal(outcome(rendered, 'excluded-empty-q2'), 'fail options-invalid', 'an empty q2 mark fails the document')

  local project = run_fixture('q2-project-mark', '--layer render')
  equal(outcome(project, 'render/plain'), 'fail options-invalid', 'q2 in tests/_quarto.yml fails the document')
  local project_code, project_out, project_err = run_stage('q2-project-mark', '--stage --q2-marked ' .. util.shell_quote(marks))
  check(project_code == 0 and project_out == '' and util.read_file(marks) == ''
    and project_err:find('tests/_quarto.yml', 1, true) ~= nil,
    'a mark from tests/_quarto.yml lists no document', project_err)
  run_stage('q2-project-mark', '--unstage')

  equal(run_stage('q2-selection', '--unstage'), 0, '--unstage exits 0')
  check(not util.exists(util.join(tests, '_extensions', 'local')), '--unstage removes the staged copy')
  equal(run_stage('q2-selection', '--unstage'), 0, '--unstage with nothing staged exits 0')

  local both = run_stage('q2-selection', '--stage --unstage')
  equal(both, 2, '--stage and --unstage together are refused')

  local exhaustive_code, exhaustive_out, exhaustive_err = run_stage('exhaustive-default', '--stage')
  check(exhaustive_code == 0 and exhaustive_out == ''
    and exhaustive_err:find('skip stray.qmd: `warnings: exhaustive` is a rule of this runner only', 1, true) ~= nil
    and exhaustive_err:find('0 of 1 documents go to q2', 1, true) ~= nil,
    'a project default of exhaustive takes the document out, and an empty list still exits 0', exhaustive_err)
  run_stage('exhaustive-default', '--unstage')

  local missing_code, missing_out, missing_err = run_stage('no-project-file', '--stage')
  check(missing_code == 2 and missing_out == '' and missing_err:find('has no `_quarto.yml`', 1, true) ~= nil
    and not util.exists(util.join(FIXTURES, 'no-project-file', '_t', '_extensions', 'local')),
    '--stage without a project file fails, writes no path, and leaves nothing staged', missing_err)

  local fail_code, fail_out = run_stage('q2-fail', '--stage')
  local listed = {}
  for _, line in ipairs(util.lines(fail_out)) do
    if pandoc.path.is_absolute(line) and line:match('%.qmd$') and util.exists(line) then
      listed[#listed + 1] = line
    end
  end
  check(fail_code == 0 and #listed == 3 and #util.lines(fail_out) == 3,
    'every line of --stage output is the absolute path of an existing document', fail_out)
  run_stage('q2-fail', '--unstage')
end

do
  -- The second q2 call of the action, with a stand-in for q2 on the PATH.
  local script = here .. '.github/actions/extension-test-q2/marked.sh'
  local dir = util.absolute(here .. 'tests/_results/fake-q2')
  pandoc.system.make_directory(dir, true)
  write_executable(util.join(dir, 'q2'), table.concat({
    '#!/usr/bin/env bash',
    'case "$3" in',
    "  *pass*) printf 'Results: \\033[32m1 passed\\033[0m, 0 failed, 0 skipped\\n' ;;",
    "  *skipped*) printf 'Results: 0 passed, 0 failed, 1 skipped\\n' ;;",
    "  *) printf 'Results: 0 passed, 1 failed, 0 skipped\\n'; exit 1 ;;",
    'esac',
    '',
  }, '\n'))
  local list = util.join(dir, 'marked.txt')
  local function marked(text)
    util.write_file(list, text)
    return util.capture('PATH=' .. util.shell_quote(dir) .. ':"$PATH" bash ' .. util.shell_quote(script) .. ' ' .. util.shell_quote(list))
  end
  local code, output = marked('/t/fails.qmd\tbroken\n/t/pass.qmd\t100% stale\n/t/skipped.qmd\tnot run\n/t/pass-two.qmd\tsecond\n')
  equal(code, 0, 'a marked document that fails does not fail the step')
  equal(util.trim(output), '::notice::/t/pass.qmd passes on q2 now. Remove its q2 mark: 100%25 stale\n'
    .. '::notice::/t/pass-two.qmd passes on q2 now. Remove its q2 mark: second',
    'only a marked document that q2 ran and passed gives a notice')
  local empty_code, empty_output = marked('')
  equal(empty_code .. ' ' .. util.trim(empty_output), '0 ', 'no marked document gives no call and no output')
  util.remove_tree(dir)
end

do
  -- The typst that the q2 action gives to q2, with a stand-in for Quarto on the PATH.
  local script = here .. '.github/actions/extension-test-q2/typst-path.sh'
  local dir = util.absolute(here .. 'tests/_results/fake-quarto')
  local typst = util.join(dir, 'tools', 'x86_64', 'typst')
  util.remove_tree(dir)
  write_executable(util.join(dir, 'quarto'),
    '#!/usr/bin/env bash\nprintf "%s\\n" ' .. util.shell_quote(dir) .. ' /the/share/path\n')
  local function typst_path(variable, redirect)
    return util.capture('(QUARTO_TYPST=' .. util.shell_quote(variable) .. ' PATH=' .. util.shell_quote(dir)
      .. ':"$PATH" bash ' .. util.shell_quote(script) .. (redirect or '') .. ')')
  end
  local missing_code, missing_output = typst_path('')
  check(missing_code == 0 and missing_output:find('::warning::Quarto has no typst at ' .. typst, 1, true) == 1,
    'a Quarto without typst gives a warning that names the file, and does not fail', missing_output)
  local _, missing_path = typst_path('', ' 2>/dev/null')
  equal(missing_path, '', 'a Quarto without typst gives no path')
  write_executable(typst, '#!/usr/bin/env bash\n')
  local code, output = typst_path('')
  equal(code .. ' ' .. util.trim(output), '0 ' .. typst, 'q2 gets the typst that Quarto ships')
  local set_code, set_output = typst_path('/my/typst')
  equal(set_code .. ' ' .. util.trim(set_output), '0 /my/typst', 'a QUARTO_TYPST that is already set stays')
  util.remove_tree(dir)
end

do
  if util.capture('q2 --version') ~= 0 then
    io.stdout:write('skip q2 and the runner agree: q2 is not available\n')
  else
    for _, fixture in ipairs({ { name = 'q2-selection', count = 4 }, { name = 'q2-fail', count = 3 } }) do
      local name = fixture.name
      local tests = util.absolute(util.join(FIXTURES, name, '_t'))
      local results = name == 'q2-selection' and selection_results or run_fixture(name, '--layer render')
      local stage_code, listed = run_stage(name, '--stage')
      local documents = util.lines(listed)
      check(stage_code == 0 and #documents == fixture.count,
        string.format('--stage lists %d documents for %s before the verdicts are compared', fixture.count, name),
        string.format('exit %d, %d lines: %s', stage_code, #documents, listed))
      for _, path in ipairs(documents) do
        local relative = path:sub(#tests + 2)
        local prefix = 'render/' .. relative:gsub('%.qmd$', '') .. '/'
        local runner_pass, cases = true, 0
        for _, case in ipairs((results or {}).cases or {}) do
          if case.id:sub(1, #prefix) == prefix then
            cases = cases + 1
            runner_pass = runner_pass and case.status == 'pass'
          end
        end
        -- Relative, because the local Docker wrapper of q2 cannot open an
        -- absolute path inside the directory it mounts.
        local q2_code, q2_output = util.capture('cd ' .. util.shell_quote(tests) .. ' && q2 call test ' .. util.shell_quote(relative))
        check(cases > 0 and runner_pass == (q2_code == 0),
          string.format('q2 and the runner agree on %s/%s', name, relative),
          string.format('runner %s over %d cases, q2 exit %d: %s', tostring(runner_pass), cases, q2_code, q2_output))
      end
      run_stage(name, '--unstage')
    end
  end
end

do
  -- A render killed from outside, as by the out-of-memory killer, leaves no
  -- log line and no error text. The console output is then kept beside the
  -- log, so the next such failure can be read after the run.
  local render = require('render')
  if util.capture('command -v ps') ~= 0 then
    io.stdout:write('skip a render that fails with no diagnostic output: the fixture needs ps\n')
  else
    local results = run_fixture('silent-failure', '--layer render')
    local kept = {}
    for _, format in ipairs({ 'html', 'gfm' }) do
      local case = find_case(results, 'render/silent/' .. format)
      local output = case and case.failure and case.failure.output
      check(case ~= nil and case.failure ~= nil and case.failure.message == render.NO_DIAGNOSTIC
        and output ~= nil and util.exists(output),
        'a render that fails with no diagnostic output keeps its console output (' .. format .. ')',
        case and (tostring(case.failure and case.failure.message) .. ' ' .. tostring(output)))
      kept[#kept + 1] = output
    end
    check(kept[1] ~= nil and kept[1] ~= kept[2], 'each format keeps its own console output', table.concat(kept, ' | '))
    -- The killed render cannot remove its session directories, so the test does.
    util.remove_tree(util.join(FIXTURES, 'silent-failure', '_t', '.quarto'))
  end

  -- A run removes the console output an earlier run kept for the same case,
  -- as it removes the log, so what is left always belongs to this run.
  run_fixture('clean', '--layer smoke')
  local tests = util.join(FIXTURES, 'clean', '_t')
  local stale = util.join(tests, '_results', 'logs', '001-smoke-generated-clean-options-defaults-html.output.log')
  util.write_file(stale, 'from an earlier run\n')
  util.capture(string.format('quarto pandoc lua %s --root %s --tests %s --tap /dev/null --quiet --layer smoke',
    util.shell_quote(RUNNER), util.shell_quote(util.join(FIXTURES, 'clean')), util.shell_quote(tests)))
  check(not util.exists(stale), 'a run removes the console output an earlier run kept for the same case', stale)
end

io.stdout:write('# unit\n')

do
  local unit = require('unit')
  local records, planned = unit.parse(table.concat({
    'TAP version 13', '1..3', 'ok 1 - first', 'not ok 2 - second', '# file.lua:4: boom', '# second line',
    'ok 3 - third\r',
  }, '\n'))
  equal(planned, 3, 'the plan line of a unit file gives the planned count')
  check(#records == 3 and records[2].ok == false and table.concat(records[2].comments, '|') == 'file.lua:4: boom|second line'
    and records[3].ok == true and records[3].description == 'third',
    'each TAP line keeps the comment lines after it, and a CRLF line still reads as a result')

  local cases = unit.grade('mod', 1, 'TAP version 13\n1..2\nok 1 - mod-a\nnot ok 2 - mod-b\n# boom\n', '', 'log')
  check(#cases == 2 and cases[1].id == 'unit/mod/mod-a' and cases[1].status == 'pass'
    and cases[2].status == 'fail' and cases[2].failure.reason == 'unit-failed' and cases[2].failure.message == 'boom',
    'a failing case carries its error as the failure message')
  cases = unit.grade('mod', 1, '', 'lua: cannot open file\n', 'log')
  check(#cases == 1 and cases[1].id == 'unit/mod/run' and cases[1].failure.reason == 'unit-no-output'
    and cases[1].failure.message == 'lua: cannot open file',
    'a file that prints no TAP line fails with the last line of standard error')
  cases = unit.grade('mod', 3, '1..1\nok 1 - mod-a\n', '', 'log')
  check(#cases == 2 and cases[2].id == 'unit/mod/exit' and cases[2].failure.reason == 'unit-exit',
    'a non-zero exit with every case passing fails the file')

  local results = run_fixture('unit', '--layer unit')
  equal(outcome(results, 'unit/greet/greet-says-hello'), 'pass nil', 'a unit case that returns passes')
  equal(outcome(results, 'unit/greet/greet-runs-from-root'), 'pass nil',
    'a unit file runs from the repository root, with EXTENSION_TEST_ROOT set and its helper on package.path')
  equal(outcome(results, 'unit/fail/fail-passes'), 'pass nil', 'a passing case beside a failing one still passes')
  local raised = find_case(results, 'unit/fail/fail-raises')
  check(raised and raised.status == 'fail' and raised.failure.reason == 'unit-failed'
    and raised.failure.message:find('sum: expected 2, got 1', 1, true) ~= nil and util.exists(raised.failure.log),
    'a unit case that raises fails with its error and keeps the log', raised and raised.failure.message)
  equal(outcome(results, 'unit/isolated/isolated-no-leak'), 'pass nil',
    'each unit file runs in a process of its own, so a global from another file is not visible')
  local broken = find_case(results, 'unit/broken/load')
  check(broken and broken.failure.reason == 'unit-load-failed' and broken.failure.message:find("'end' expected", 1, true) ~= nil,
    'a unit file that does not load fails with the Lua error', broken and broken.failure.message)
  equal(outcome(results, 'unit/early/plan'), 'fail unit-incomplete',
    'a unit file whose process ends before every case reported fails')
  equal(outcome(results, 'unit/early/early-a'), 'pass nil', 'the cases that ran before the early end are kept')
  check(find_case(results, 'unit/notes') == nil, 'a file that does not end in `_test.lua` is not run')
  check(results and results.status == 'fail' and results.layer_order[1] == 'unit', 'the unit layer fails the run')

  if util.timeout_command() then
    local cwd = pandoc.system.get_working_directory()
    local hang_root = pandoc.path.join({ cwd, FIXTURES, 'unit-hang' })
    local emitted = {}
    unit.run({
      root = hang_root,
      tests = hang_root .. '/_t',
      extension_dir = pandoc.path.join({ cwd, here, '_extensions/extension-test' }),
      timeout = 1,
    }, function(case) emitted[#emitted + 1] = case end)
    check(#emitted == 1 and emitted[1].id == 'unit/hang/timeout' and emitted[1].status == 'fail'
      and emitted[1].failure.reason == 'unit-timeout' and emitted[1].failure.message:find('1 seconds', 1, true) ~= nil,
      'a unit file that outlives the time limit fails with a case of its own', emitted[1] and emitted[1].failure.message)
  end
  equal(outcome(run_fixture('clean', '--layer unit'), 'unit/discover'), 'skip no-unit-tests',
    'a tests directory with no `unit/*_test.lua` file skips the unit layer')
  local _, usage = util.capture('quarto pandoc lua ' .. util.shell_quote(RUNNER) .. ' --layer units')
  check(usage:find('unknown layer `units`', 1, true) ~= nil, '--layer refuses a name that is not a layer', usage)
end

io.stdout:write('# shard\n')

do
  local shard = require('shard')

  local parsed = shard.parse('2/4')
  check(parsed and parsed.index == 2 and parsed.count == 4, 'a shard is read as an index and a count')
  for _, text in ipairs({ '', '2', '0/2', '3/2', '1/0', '-1/2', '1.5/2', '1/2/3', ' 1/2', 'invalid/9' }) do
    local value, err = shard.parse(text)
    check(value == nil and err ~= nil, string.format('the shard `%s` is refused', text))
  end

  -- Pinned, because a change to the assignment between two runner versions
  -- would make shards of different versions disagree on who runs a case.
  equal(shard.of('book', 3), 1, 'the shard of `book` is stable')
  equal(shard.of('site', 3), 2, 'the shard of `site` is stable')
  equal(shard.of('document.qmd', 3), 3, 'the shard of `document.qmd` is stable')

  local documents = {}
  for index = 1, 40 do
    documents[index] = { relative = 'folder/case-' .. index .. '.qmd' }
  end
  equal(#shard.filter(documents, nil), #documents, 'without a shard every document is kept')
  local misplaced = 0
  for count = 1, 8 do
    local seen = {}
    for index = 1, count do
      for _, document in ipairs(shard.filter(documents, { index = index, count = count })) do
        seen[document.relative] = (seen[document.relative] or 0) + 1
      end
    end
    for _, document in ipairs(documents) do
      if seen[document.relative] ~= 1 then
        misplaced = misplaced + 1
      end
    end
  end
  equal(misplaced, 0, 'for 1 to 8 shards every document is in exactly one shard')
end

do
  --- The number of times each case identifier occurs.
  local function count_ids(results, counts)
    for _, case in ipairs((results or {}).cases or {}) do
      counts[case.id] = (counts[case.id] or 0) + 1
    end
    return counts
  end

  local whole = count_ids(run_fixture('project-book'), {})
  local split, layers = {}, {}
  for index = 1, 3 do
    local results = run_fixture('project-book', '--shard ' .. index .. '/3')
    count_ids(results, split)
    layers[index] = table.concat((results or {}).layer_order or {}, ' ')
  end
  local differences = {}
  for id, count in pairs(whole) do
    if split[id] ~= count then
      differences[#differences + 1] = id
    end
  end
  for id in pairs(split) do
    if not whole[id] then
      differences[#differences + 1] = id
    end
  end
  check(next(whole) ~= nil and #differences == 0,
    'three shards together run the cases of a whole run, each once', table.concat(differences, ', '))
  equal(layers[1], 'conformance unit render smoke', 'the first shard runs every layer')
  equal(layers[2], 'render', 'a later shard runs the render layer only')

  local empty = run_fixture('project-book', '--shard 4/4')
  equal(outcome(empty, 'render/shard'), 'skip empty-shard', 'a shard with no document reports a skip')
  equal(empty and empty.summary.total, 1, 'a shard with no document reports nothing else')

  equal(outcome(run_fixture('clean', '--layer unit --shard 2/2'), 'unit/shard'), 'skip empty-shard',
    'a later shard of a layer it does not run reports a skip')

  local code, _, stderr = run_stage('clean', '--stage --shard 1/2')
  check(code == 2 and stderr:find('`--shard` cannot be used', 1, true) ~= nil, '`--shard` with `--stage` is refused', stderr)
  code, _, stderr = run_stage('clean', '--shard 3/2')
  check(code == 2 and stderr:find('3/2', 1, true) ~= nil, 'an index above the count is refused', stderr)
end

io.stdout:write('# filter\n')

do
  local render = require('render')
  local docs = { { relative = 'deck/chrome-gold.qmd' }, { relative = 'deck/plain.qmd' }, { relative = 'book' } }
  equal(#render.filter(docs, 'deck/chrome-*'), 1, 'filter matches a glob')
  equal(#render.filter(docs, 'tests/deck/chrome-gold.qmd'), 1, 'filter accepts the folder and the suffix')
  equal(#render.filter(docs, 'deck/*'), 2, 'star matches every document of a folder')
  equal(#render.filter(docs, 'deck/plai?'), 1, 'a question mark matches one character')
  equal(#render.filter(docs, 'book'), 1, 'filter matches a project folder')
  equal(#render.filter(docs, 'deck'), 0, 'filter is anchored')
  equal(#render.filter(docs, 'deck.plain'), 0, 'a dot is literal')
end

do
  local results = run_fixture('warnings', '--filter count-matched')
  local others = {}
  for _, case in ipairs((results or {}).cases or {}) do
    if case.id ~= 'render/count-matched/html' then
      others[#others + 1] = case.id
    end
  end
  equal(outcome(results, 'render/count-matched/html'), 'pass nil', '`--filter` runs the render cases of the document')
  check(#others == 0, '`--filter` runs no other case', table.concat(others, ', '))
  equal(table.concat((results or {}).layer_order or {}, ' '), 'render', '`--filter` runs the render layer only')

  local keys = run_fixture('project-tests-keys', '--filter document')
  check(find_case(keys, 'render/document') ~= nil and find_case(keys, 'render/_config') == nil,
    '`--filter` skips the project check')

  os.remove(util.join(FIXTURES, 'warnings', '_t', 'results.json'))
  local none, output = run_fixture('warnings', "--filter 'nothing-*'")
  check(none == nil and output:find('no document matches `--filter nothing-*`', 1, true) ~= nil,
    'a filter that matches nothing writes no result', output)
  equal(run_stage('warnings', "--filter 'nothing-*'"), 2, 'a filter that matches nothing exits 2')
  local _, listed = run_stage('warnings', '--list --filter count-matched')
  check(listed:find('filter:   count-matched\n', 1, true) ~= nil, '`--list` prints the filter', listed)

  for _, refused in ipairs({
    { '--filter x --shard 1/2', '`--filter` cannot be used with `--shard`' },
    { '--filter x --stage', '`--filter` cannot be used with `--stage` or `--unstage`' },
    { '--filter x --unstage', '`--filter` cannot be used with `--stage` or `--unstage`' },
    { '--filter x --layer unit', '`--filter` runs the render layer only' },
    { '--filter x --filter y', '`--filter` can be given once only' },
  }) do
    local code, _, stderr = run_stage('clean', refused[1])
    check(code == 2 and stderr:find(refused[2], 1, true) ~= nil, string.format('`%s` is refused', refused[1]), stderr)
  end
end

io.stdout:write('# document options\n')

do
  local documents = require('documents')
  local loaded = assert(schema.load_schema(FIXTURES .. '/document-options/_extensions/docopt/_schema.yml'))
  local function found(text)
    local list, err = documents.check_text(text, 'docopt', loaded)
    return list and table.concat(list, ' | ') or ('nil ' .. tostring(err))
  end
  equal(found('---\nextensions:\n  docopt:\n    colour: red\n---\n'), '', 'a declared option passes')
  equal(found('---\nextensions:\n  docopt:\n    color: red\n    box:\n      width: 1\n---\n'), '',
    'an alias and a declared property pass')
  equal(found('---\nextensions:\n  docopt:\n    extra:\n      other: 1\n---\n'), '',
    'a property of an object without `additionalProperties: false` is free')
  equal(found('---\nextensions:\n  docopt:\n    box:\n      depth: 1\n---\n'), 'extensions.docopt.box.depth',
    'an undeclared property of an object with `additionalProperties: false` is reported')
  equal(found('---\nextensions:\n  other:\n    anything: 1\n---\n'), '', 'the options of another extension are not checked')
  equal(found('::: {.note tone="x" data-y="1" size="2"}\n:::\n'), '.note size',
    'a class takes `_any` and `data-` attributes, and no attribute of another group')
  equal(found('[x]{.panel size="2" depth="3"}\n'), '.panel depth', 'the attributes of a span are checked too')
  equal(found('::: {.note .panel size="2" tone="x"}\n:::\n'), '',
    'an element with two declared classes takes the attributes of both groups')
  equal(found('::: {.note .panel colour="red"}\n:::\n'), '.note colour',
    'an attribute that no group of the element declares is reported once, with the first declared class')
  equal(found('::: {.note style="color: red" lang="fr" aria-label="x"}\n:::\n'), '',
    'a Pandoc attribute that any element carries is free')
  equal(found('::: {.note layout-ncol="2" fig-cap="x"}\n:::\n'), '', 'a layout or caption attribute of Quarto is free')
  equal(found('---\nextensions:\n  docopt:\n    nope: 1\n_quarto:\n  tests:\n    html:\n      shouldError: false\n---\n'),
    'nil nil', 'a shouldError key of any value takes the document out, as in the render layer')
  equal(found('::: {.note colour="red"}\n:::\n\n::: {.note colour="red"}\n:::\n'), '.note colour',
    'an undeclared attribute that two elements repeat is named once')
  equal(found('---\nextensions:\n  docopt: false\n---\n'), '', 'an extension switched off with a scalar is not checked')
  equal(found('---\n_quarto: true\n---\n'), '', 'a `_quarto` key that is not a map does not stop the run')
  local unreadable = found('---\nbroken: [\n---\n')
  check(unreadable:find('^nil Error parsing YAML metadata') ~= nil or unreadable:find('^nil ') ~= nil,
    'a document that Pandoc refuses to read gives an error, not a list', unreadable)
  equal(found('---\nextensions:\n  docopt:\n    nope: 1\n_quarto:\n  tests:\n    html:\n      shouldError: true\n---\n'),
    'nil nil', 'a document that expects an error is not checked')

  local results = run_fixture('document-options', '--layer conformance')
  local bad = find_case(results, 'conformance/document-options/docopt/bad')
  check(bad and bad.status == 'fail' and bad.failure.reason == 'undeclared-option'
    and bad.failure.message == 'the schema does not declare `.note colour`, `.panel colour`, '
      .. '`extensions.docopt.box.height`, `extensions.docopt.colur`',
    'every undeclared option and attribute of a document is named', bad and bad.failure.message)
  equal(outcome(results, 'conformance/document-options/docopt/sub/nested'), 'fail undeclared-option',
    'a document in a subdirectory is checked')
  equal(outcome(results, 'conformance/document-options/docopt/unreadable'), 'fail document-unreadable',
    'a document that Pandoc cannot read fails with its own reason')
  check(find_case(results, 'document-options/docopt/_partial') == nil,
    'a document whose file name starts with `_` is not a test document')
  check(find_case(results, 'document-options/docopt/good') == nil
    and find_case(results, 'document-options/docopt/expects-error') == nil
    and find_case(results, 'document-options/docopt/_skip') == nil,
    'a clean document, a shouldError document and a document under `_` give no case')
  equal(outcome(run_fixture('no-schema', '--layer conformance'), 'conformance/document-options/bare'),
    'skip no-usable-schema', 'an extension with no schema skips the document check')
  equal(outcome(run_fixture('clean', '--layer conformance'), 'conformance/document-options/clean'),
    'skip no-documents', 'a tests directory with no document skips the document check')
end

io.stdout:write('# coverage\n')

do
  local function load(name)
    return schema.load_schema(util.join(FIXTURES, 'coverage/_extensions/' .. name .. '/_schema.yml'))
  end
  local loaded, keyed = load('covered'), load('keyed')

  local function list_equal(actual, expected, description)
    equal(table.concat(actual, ' '), table.concat(expected, ' '), description)
  end
  local function used_text(text, name, with)
    local found, err = coverage.uses(text, name or 'covered', with or loaded)
    return found and util.sorted_keys(found) or { 'error', tostring(err) }
  end
  local function used(yaml, name, with)
    return used_text('---\n' .. yaml .. '\n---\n', name, with)
  end
  local function used_body(body)
    return used_text(body .. '\n')
  end

  list_equal(coverage.items(loaded), {
    'attributes.covered.level', 'cells.covered.scale', 'classes.covered',
    'formats.covered-html.logo',
    'options.box', 'options.box.colour', 'options.enabled',
    'options.groups', 'options.groups[].name', 'options.size',
    'shortcodes.mark.arguments.text', 'shortcodes.mark.attributes.tone',
    'shortcodes.mark.attributes.tone@shade',
  }, 'every declared item has an id')

  list_equal(used('extensions: {covered: {size: 1}}'), {}, 'the default as a number is not a use')
  list_equal(used('extensions: {covered: {size: "1"}}'), {}, 'the default as a string is not a use')
  list_equal(used('extensions: {covered: {size: 2}}'), { 'options.size' }, 'another value is a use')
  list_equal(used('extensions: {covered: {enabled: true}}'), {}, 'a boolean default is not a use')
  list_equal(used('extensions: {covered: {enabled: false}}'), { 'options.enabled' }, 'the other boolean is a use')
  list_equal(used('extensions: {covered: {box: {colour: red}}}'), { 'options.box', 'options.box.colour' },
    'a property covers its parent')
  list_equal(used('extensions: {covered: {groups: [{name: a}]}}'), { 'options.groups', 'options.groups[].name' },
    'a property of an array item covers the array')
  list_equal(used('extensions: {covered: {box: {}, groups: []}}'), {}, 'an empty value is not a use')
  list_equal(used('extensions: {other: {size: 2}}'), {}, 'an option of another extension is not a use')
  do
    local defaults = { options = {
      list = { type = 'array', default = { 'a', 'b' } },
      map = { type = 'object', default = { x = 1, y = 'z' } },
      parent = { type = 'object', properties = { child = { type = 'integer', default = 3 } } },
      version = { type = 'string', default = '1.1' },
      ['long-name'] = { type = 'string', aliases = { 'short' } },
    } }
    local function values(yaml)
      return used('extensions: {x: {' .. yaml .. '}}', 'x', defaults)
    end
    list_equal(values('list: [a, b], map: {y: z, x: 1}, parent: {child: 3}'), {},
      'a structured default is not a use, whatever the order of its keys')
    list_equal(values('list: [b, a], map: {y: z}'), { 'options.list', 'options.map' },
      'a structured value that differs from the default is a use')
    list_equal(values('list: []'), { 'options.list' }, 'an empty list is a use when the default is not empty')
    list_equal(values('version: "1.10"'), { 'options.version' }, 'a numeric string stays a string for a string option')
    list_equal(values('long_name: a'), { 'options.long-name' }, 'an underscore counts as a hyphen')
    list_equal(values('short: a'), { 'options.long-name@short' }, 'an alias of an option covers the alias only')
  end

  list_equal(used('format: {html: {extensions: {covered: {size: 2}}}}'), { 'options.size' },
    'an option under a format counts')
  equal(coverage.uses('---\nformat: {html: {extensions: {covered: {size: 2}}}}\n---\n', 'covered', loaded)
    ['options.size'].html, true, 'an option under a format names the format')
  equal(coverage.uses('---\nextensions: {covered: {size: 2}}\n---\n', 'covered', loaded)['options.size'], true,
    'an option at the top level holds for every format')
  list_equal(used('format: covered-html\nlogo: a.svg'), { 'formats.covered-html.logo' },
    'a format option at the top level counts')
  list_equal(used('format: {covered-html: {logo: a.svg}}'), { 'formats.covered-html.logo' },
    'a format option under its format counts')
  list_equal(used('format:\n  covered-html:\nlogo: a.svg'), { 'formats.covered-html.logo' },
    'a format key with no value names the format')
  list_equal(used('format: html\nlogo: a.svg'), {}, 'only with that format')
  list_equal(used('keyed-options: {on: false}', 'keyed', keyed), { 'options.on' }, 'the options key is read')
  list_equal(used('format: {revealjs: {keyed-options: {on: false}}}', 'keyed', keyed), { 'options.on' },
    'the options key is read under a format')
  list_equal(used('extensions: {keyed: {on: false}}', 'keyed', keyed), {},
    'with an options key, `extensions.<name>` is not read')

  local element = { 'attributes.covered.level', 'classes.covered' }
  list_equal(used_body('# Title {.covered level=2}'), element, 'a heading counts')
  list_equal(used_body('![a](b.png){.covered level=2}'), element, 'an image counts')
  list_equal(used_body('[a](b.html){.covered level=2}'), element, 'a link counts')
  list_equal(used_body('```{.covered level=2}\na\n```'), element, 'a code block counts')
  list_equal(used_body('`a`{.covered level=2}'), element, 'inline code counts')
  local function captioned(attributes)
    return used_body('| a |\n|---|\n| b |\n\n: Caption {' .. attributes .. '}')
  end
  list_equal(captioned('#tbl-a .covered level="2"'), element, 'a table with a `#tbl-` identifier counts')
  list_equal(captioned('.covered level="a .b"'), { 'classes.covered' },
    'without the identifier, Quarto gives a filter the class of a table caption only')
  list_equal(captioned('not an attribute'), {}, 'a caption that ends with braces is not an attribute list')
  list_equal(used_body('::: {.covered level=2}\na\n:::'), element, 'a div counts')
  list_equal(used_body('[a]{.other level=2}'), {}, 'an attribute without the class of its group does not count')
  list_equal(used_body('```{covered}\n1\n\n[a]{.covered level=2}\n```'), {}, 'the code of a cell is not Markdown')
  do
    local groups = { attributes = {
      _any = { tone = {}, own = {} }, CodeBlock = { frame = {} }, modal = { size = {} }, note = { tone = {} },
    } }
    list_equal(used_text('```{.r frame=1}\na\n```\n', 'x', groups), { 'attributes.CodeBlock.frame' },
      'an element group counts')
    list_equal(used_text('[a]{own=1 tone=1}\n', 'x', groups), { 'attributes._any.own', 'attributes._any.tone' },
      'the `_any` group counts for each element')
    list_equal(used_text('[a]{.note tone=1}\n', 'x', groups), { 'attributes.note.tone' },
      'the group of the class owns an attribute that `_any` also declares')
    list_equal(used_text('::: {#modal-a size=1}\na\n:::\n', 'x', groups), { 'attributes.modal.size' },
      'the prefix of an identifier names a group')
  end

  list_equal(used_body('{{< mark "a" tone=red >}}'),
    { 'shortcodes.mark.arguments.text', 'shortcodes.mark.attributes.tone' }, 'a call counts')
  list_equal(used_body('{{< mark shade=red >}}'), { 'shortcodes.mark.attributes.tone@shade' },
    'an alias covers the alias only')
  list_equal(used_body('`{{< mark a >}}`'), {}, 'a call in code does not count')
  list_equal(used_body('``a ` {{< mark a >}}``'), {}, 'a call in a longer code span does not count')
  list_equal(used_body('a ` b {{< mark a >}}'), { 'shortcodes.mark.arguments.text' }, 'a lone backtick opens no code')
  list_equal(used_body('{{{< mark a >}}}'), {}, 'an escaped call does not count')
  list_equal(used_body('{{</* mark a */>}}'), {}, 'a call in the comment form does not count')
  list_equal(used_body('<!-- {{< mark a >}} -->'), {}, 'a call in an HTML comment does not count')
  list_equal(used_body('```\n{{< mark a >}}\n```'), {}, 'a call in a code block does not count')
  list_equal(used_body('````\n```\n{{< mark a >}}\n```\n````'), {}, 'a shorter fence does not close a code block')
  list_equal(used_body('> - ~~~\n>   {{< mark a >}}\n>   ~~~\n\n{{< mark b >}}'), { 'shortcodes.mark.arguments.text' },
    'a call after a nested code block counts')
  list_equal(used_text('---\ntitle: a\n_quarto: {tests: {html: {ensureFileRegexMatches: [["{{< mark a >}}"]]}}}\n---\n'),
    {}, 'a call in the front matter does not count')
  do
    local function described(text)
      local out = {}
      for _, call in ipairs(coverage.shortcode_calls(text)) do
        local attributes = {}
        for _, key in ipairs(util.sorted_keys(call.attributes)) do
          attributes[#attributes + 1] = key .. '=' .. call.attributes[key]
        end
        out[#out + 1] = call.name .. '(' .. table.concat(call.args, ',') .. ';' .. table.concat(attributes, ',') .. ')'
      end
      return table.concat(out, ' ')
    end
    equal(described('{{< a "x y" \'z >}}\' k="v \\" w" >}} {{<b>}}\n'), 'a(x y,z >}};k=v " w) b(;)',
      'a quoted value keeps its spaces, its escapes and a closing delimiter')
    equal(described('{{< a https://x.y/?q=1 >}}\n'), 'a(https://x.y/?q=1;)', 'an address is an argument')
    equal(described('{{< a {{< meta b >}} c >}}\n'), 'meta(b;) a({{< meta b >}},c;)', 'a nested call is read')
    equal(described('{{< a "b\n\n{{< c >}}\n'), 'c(;)', 'a call that does not end is not a call')
  end

  list_equal(used_body('```{covered}\n#| scale: 2\n1\n```'), { 'cells.covered.scale' }, 'a cell option counts')
  list_equal(used_body('```{covered}\n//| scale: 2\n1\n```'), { 'cells.covered.scale' },
    'a cell option with another comment character counts')
  list_equal(used_body('1. a\n\n   ```{covered}\n   #| scale: 2\n   ```'), { 'cells.covered.scale' },
    'a cell in a list counts')
  list_equal(used_body('```{covered}\n1\n#| scale: 2\n```'), {}, 'a cell option after the code does not count')
  list_equal(used_body('```{python}\n#| scale: 2\n```'), {}, 'a cell of another language does not count')
  list_equal(used_body('```{{covered}}\n#| scale: 2\n```'), {}, 'an escaped cell does not count')
  list_equal(used_body('````markdown\n```{covered}\n#| scale: 2\n```\n````'), {}, 'a cell in a code block does not count')

  local tree = here .. 'tests/_results/coverage'
  local SIZE = 'extensions: {covered: {size: 2}}\n'
  local PATTERN = 'html: {ensureFileRegexMatches: [["a"]]}'
  local function document(front, tests, body)
    return '---\n' .. front .. '_quarto: {tests: {' .. tests .. '}}\n---\n\n' .. (body or 'a') .. '\n'
  end
  local function check_tree(files, settings, extensions)
    util.remove_tree(tree)
    for path, text in pairs(files) do
      util.write_file(util.join(tree, path), text)
    end
    local cases = {}
    coverage.run(extensions or { { name = 'covered', schema = loaded } }, tree, settings or { exempt = {} }, function(case)
      cases[#cases + 1] = case
    end)
    util.remove_tree(tree)
    return table.unpack(cases)
  end
  local function covers(files)
    local case = check_tree(files)
    local out = {}
    for _, id in ipairs(util.sorted_keys(case.coverage)) do
      if #case.coverage[id] > 0 then
        out[#out + 1] = id .. '=' .. table.concat(case.coverage[id], ',')
      end
    end
    return table.concat(out, ' ')
  end
  equal(covers({ ['a.qmd'] = document(SIZE, PATTERN) }), 'options.size=a.qmd', 'a document with a pattern covers its items')
  equal(covers({ ['a.qmd'] = document(SIZE, 'run: {extension-test: {check: "true"}}') }), 'options.size=a.qmd',
    'a document with its own check covers its items')
  equal(covers({ ['a.qmd'] = document(SIZE, PATTERN .. ', run: {extension-test: {q2: "A known failure."}}') }),
    'options.size=a.qmd', 'a document with a `q2` mark covers its items, because the mark changes the q2 run only')
  equal(covers({ ['a.qmd'] = '---\n' .. SIZE .. '_quarto:\n  tests:\n    html:\n      ensureFileRegexMatches:\n'
    .. "        - - 'a'\n          - 'b'\n        - - 'c'\n---\n\na b\n" }),
    'options.size=a.qmd', 'the patterns of a list nested on the dash line count')
  equal(covers({ ['a.qmd'] = document(SIZE, 'html: {noErrors: true}') }), '', 'a document that asserts nothing covers nothing')
  equal(covers({ ['a.qmd'] = document(SIZE, 'html: {ensureFileRegexMatches: [[], ["a"]]}') }), '',
    'a pattern that must not match is not sufficient')
  equal(covers({
    ['a.qmd'] = document(SIZE, 'html: {noErrors: true}'),
    ['_quarto.yml'] = '_quarto: {tests: {run: {extension-test: {check: "true"}}}}\n',
  }), '', 'a check of the tests project does not count')
  equal(covers({ ['a.qmd'] = document(SIZE, 'pdf: {ensurePdfRegexMatches: [["a"]]}') }), '',
    'a pattern that the runner does not execute does not count')
  equal(covers({ ['a.qmd'] = document(SIZE, PATTERN .. ', typst: {shouldError: true}') }), '',
    'a document that expects an error covers nothing')
  equal(covers({ ['a.qmd'] = '---\n' .. SIZE
      .. '_quarto:\n  tests:\n    html:\n      ensureFileRegexMatches: [["a"]]\n    typst:\n      shouldError:\n---\n' }), '',
    'a `shouldError` key with no value takes the document out')
  equal(covers({ ['a.qmd'] = document(SIZE, PATTERN .. ', run: {skip: true}') }), '', 'a skipped document covers nothing')
  equal(covers({ ['generated/a.qmd'] = document(SIZE, PATTERN) }), '', 'a generated document covers nothing')
  equal(covers({ ['a.qmd'] = document('format: {typst: {extensions: {covered: {size: 2}}}}\n', PATTERN) }), '',
    'an option under a format without a pattern does not count')
  equal(covers({ ['a.qmd'] = document('format: {html: {extensions: {covered: {size: 2}}}}\n', PATTERN) }),
    'options.size=a.qmd', 'an option under a format with a pattern counts')

  local PROJECT = 'project: {type: book}\n' .. SIZE
  equal(covers({ ['book/_quarto.yml'] = PROJECT, ['book/index.qmd'] = document('', PATTERN) }),
    'options.size=book/_quarto.yml', 'an option of a project case that asserts counts')
  equal(covers({ ['book/_quarto.yml'] = '---\n' .. PROJECT, ['book/index.qmd'] = document('', PATTERN) }),
    'options.size=book/_quarto.yml', 'a project file can start with `---`')
  do
    local case = check_tree({
      ['book/_quarto.yml'] = PROJECT .. '---\nother: 1\n', ['book/index.qmd'] = document('', PATTERN),
    })
    check(case.failure.message:find('`book/_quarto.yml` cannot be read', 1, true) ~= nil,
      'a project file with a second YAML document is not cut at its `---`', case.failure.message)
  end
  equal(covers({ ['.hidden/a.qmd'] = document(SIZE, PATTERN), ['_skip/a.qmd'] = document(SIZE, PATTERN) }),
    'options.size=.hidden/a.qmd', 'the test documents are those that the render layer collects')
  equal(covers({
    ['book/_quarto.yml'] = PROJECT .. '_quarto: {tests: {' .. PATTERN .. '}}\n', ['book/index.qmd'] = 'a\n',
  }), 'options.size=book/_quarto.yml', 'a pattern in the file of a project case counts')
  equal(covers({
    ['book/_quarto.yml'] = 'format: {covered-html: default}\n',
    ['book/index.qmd'] = document('', 'covered-html: {ensureFileRegexMatches: [["a"]]}'),
    ['book/parts/one.qmd'] = '---\nlogo: a.svg\n---\n\n[a]{.covered}\n',
  }), 'classes.covered=book/parts/one.qmd formats.covered-html.logo=book/parts/one.qmd',
    'each document of a project case takes the formats and the assertions of its index')
  equal(covers({ ['_quarto.yml'] = SIZE, ['a.qmd'] = document('', PATTERN) }), '',
    'an option of the tests project does not count for a document')
  do
    local case = check_tree({ ['site/_quarto.yml'] = PROJECT, ['site/main.qmd'] = document('', PATTERN) })
    check(case.failure.message:find('the project `site` has no `index.qmd`', 1, true) ~= nil,
      'a project case without an index covers nothing, and the message says so', case.failure.message)
  end

  local ALL = {}
  for _, id in ipairs(coverage.items(loaded)) do
    ALL[id] = 'A reason.'
  end
  local function exempt(changes)
    local out = {}
    for id, text in pairs(ALL) do
      out[id] = text
    end
    for id, text in pairs(changes or {}) do
      out[id] = text or nil
    end
    return { exempt = out }
  end

  do
    local case = check_tree({ ['a.qmd'] = document(SIZE, PATTERN) }, exempt({ ['options.size'] = false, ['options.box'] = false }))
    equal(verdict(case), 'fail not-covered', 'an item that no document covers fails')
    check(case.failure.message:find('`options.box`', 1, true) ~= nil
      and case.failure.message:find('options.size', 1, true) == nil,
      'the message names the missing item only', case.failure.message)
    equal(verdict(check_tree({ ['a.qmd'] = document(SIZE, PATTERN) }, exempt({ ['options.size'] = false }))), 'pass nil',
      'the case passes when each item is covered or exempt')
    local empty = check_tree({ ['_partial.qmd'] = document(SIZE, PATTERN) })
    local named = 0
    for _ in empty.failure.message:gmatch('`[%w%._%-%[%]@]+`') do
      named = named + 1
    end
    equal(verdict(empty) .. ' ' .. named, 'fail not-covered 13', 'without a test document, every item is missing')
    equal(verdict(check_tree({}, nil, { { name = 'x' } })), 'skip no-usable-schema', 'an extension without a schema is a skip')
    equal(verdict(check_tree({}, nil, { { name = 'x', schema = {} } })), 'pass nil', 'a schema that declares no item passes')
  end

  do
    local case, advisory = check_tree({}, exempt({ ['options.box'] = 'defect: the colour is ignored.' }))
    equal(verdict(case), 'pass nil', 'an exemption for a defect removes the item')
    equal(advisory and (advisory.id .. ' ' .. advisory.status), 'conformance/coverage/covered/defect pass',
      'an exemption for a defect gives an advisory')
    equal(advisory and advisory.diagnostics.warnings[1], '`options.box` is not tested, defect: the colour is ignored.',
      'the advisory names the item and the defect')
    equal((select(2, check_tree({}, exempt()))), nil, 'an ordinary exemption gives no advisory')
    local ours, gone = check_tree({}, exempt({ ['options.gone'] = 'A reason.' }))
    equal(verdict(ours) .. ' ' .. tostring(gone and gone.id) .. ' ' .. verdict(gone),
      'pass nil conformance/coverage-exemptions fail stale-exemption', 'an exemption of an unknown item fails once')
    equal(verdict(check_tree({ ['a.qmd'] = document(SIZE, PATTERN) }, exempt())), 'fail stale-exemption',
      'an exemption of a covered item fails')
    local both = { { name = 'covered', schema = loaded }, { name = 'keyed', schema = keyed } }
    local first, second, third = check_tree({}, exempt({ ['options.on'] = 'A reason.' }), both)
    equal(verdict(first) .. ', ' .. verdict(second) .. ', ' .. verdict(third), 'pass nil, pass nil, missing',
      'an exemption for another extension of the repository is not stale')
    local broken = check_tree({ ['a.qmd'] = '---\nx: &a 1\n---\n' })
    check(broken.failure.message:find('`a.qmd` cannot be read', 1, true) ~= nil,
      'the message names a document that the runner cannot read', broken.failure.message)
  end

  do
    local descriptors = schema.load_schema(here .. '_extensions/extension-test/test-schema.yml').options
    local function settings(block)
      util.write_file(util.join(tree, '_quarto.yml'), block)
      local read = coverage.settings(tree, descriptors)
      util.remove_tree(tree)
      return read
    end
    local function block(value)
      return '_quarto: {tests: {run: {extension-test: {coverage: ' .. value .. '}}}}\n'
    end
    equal(settings(block('{exempt: {"options.groups[].name": "A reason."}}')).exempt['options.groups[].name'], 'A reason.',
      'the reader accepts an id with brackets')
    for value, description in pairs({
      ['{exempt: {options.size: ""}}'] = 'an empty reason is refused',
      ['{exempt: {options.size: " "}}'] = 'a blank reason is refused',
      ['{exempt: true}'] = 'an `exempt` that is not a map is refused',
      ['{required: true}'] = 'an unknown key of `coverage` is refused',
    }) do
      local read = settings(block(value))
      equal(read.problem and verdict(check_tree({}, read)), 'fail options-invalid', description)
    end
    equal(settings('project: {type: default}\n').problem, nil, 'a tests project without `coverage` is valid')
    check(settings('x: &a 1\n').note ~= nil, 'a project file that the runner cannot read gives a note')
  end

  local results = run_fixture('coverage', '--layer conformance --layer render')
  local case = find_case(results, 'conformance/coverage/covered')
  equal(outcome(results, 'conformance/coverage/covered'), 'fail not-covered', 'a missing item fails the run')
  equal(case and table.concat((case.coverage or {})['options.size'] or {}, ' '), 'size.qmd',
    '`results.json` names the documents that cover an item')
  equal(case and #((case.coverage or {})['options.box'] or { 1 }), 0, '`results.json` has an empty list for a missing item')
  equal(outcome(results, 'conformance/coverage/keyed/defect'), 'pass nil', 'a defect shows in the run')
  equal(outcome(results, 'render/size/html'), 'pass nil', '`coverage` in the tests project does not fail a document')
  equal(outcome(results, 'render/own-coverage'), 'fail options-invalid', '`coverage` in a document fails that document')
end

io.stdout:write('# yaml strict\n')

do
  local function duplicate(text)
    local key, line = conformance.duplicate_key(text)
    return key and (key .. '@' .. line) or 'none'
  end
  equal(duplicate('a: 1\nb: 2\n'), 'none', 'distinct keys are not a duplicate')
  equal(duplicate('a: 1\nb: 2\na: 3\n'), 'a@3', 'a repeated top-level key is a duplicate')
  equal(duplicate('options:\n  colour:\n    type: string\n  colour:\n    type: string\n'), 'colour@4',
    'a repeated nested key is a duplicate')
  equal(duplicate('a:\n  x: 1\nb:\n  x: 2\n'), 'none', 'the same key under two parents is not a duplicate')
  equal(duplicate('list:\n  - name: a\n    v: 1\n  - name: b\n    v: 2\n'), 'none',
    'the same key in two items of a list is not a duplicate')
  equal(duplicate('text: |\n  a: 1\n  a: 2\nother: x # a: 1\n'), 'none',
    'a block scalar and a comment are not read as keys')
  equal(duplicate('"a": 1\n' .. "'a': 2\n"), 'a@2', 'a quoted key counts as the bare key')
  local results = run_fixture('yaml-strict', '--layer conformance')
  equal(outcome(results, 'conformance/schema/strict'), 'pass nil',
    'the schema reader of the framework accepts a plain value that starts with a backtick')
  local strict = find_case(results, 'conformance/yaml-strict/strict/_schema.yml')
  check(strict and strict.status == 'fail' and strict.failure.reason == 'yaml-strict'
    and strict.failure.message:find('a strict YAML reader refuses `_schema.yml`', 1, true) ~= nil,
    'a strict YAML reader refuses that value in `_schema.yml`', strict and strict.failure.message)
  equal(outcome(results, 'conformance/yaml-strict/strict/_extension.yml'), 'pass nil',
    'a leading blank line and a leading `---` line do not fail `_extension.yml`')
  local blank = find_case(results, 'conformance/yaml-strict/blank/_schema.yml')
  check(blank and blank.status == 'fail' and blank.failure.message:find('duplicate key "colour"', 1, true) ~= nil,
    'a blank line after the leading `---` line does not hide a duplicate key', blank and blank.failure.message)
  equal(outcome(run_fixture('clean', '--layer conformance'), 'conformance/yaml-strict/clean/_schema.yml'), 'pass nil',
    'a clean `_schema.yml` passes the strict read')
end

io.stdout:write('# determinism\n')

do
  --- The findings of the vendored validator arrive in hash order, which
  --- differs per process, so this compares the parts a reader would diff.
  local function fingerprint(results)
    local lines = {}
    for _, case in ipairs((results or {}).cases or {}) do
      lines[#lines + 1] = table.concat({
        case.id, case.status,
        (case.failure and case.failure.reason) or '',
        (case.failure and case.failure.message) or '',
        table.concat((case.diagnostics or {}).warnings or {}, '~'),
      }, '|')
    end
    return table.concat(lines, '\n')
  end

  local first = fingerprint(run_fixture('clean'))
  local second = fingerprint(run_fixture('clean'))
  local third = fingerprint(run_fixture('bad-default'))
  local fourth = fingerprint(run_fixture('bad-default'))
  check(first == second and first ~= '',
    'two runs of the passing fixture produce identical cases')
  check(third == fourth and third ~= '',
    'two runs of the failing fixture produce identical cases and messages')
end

io.stdout:write('# check helpers\n')

do
  local helpers = util.shell_quote(FIXTURES .. '/check-helpers/helpers.sh')

  --- Run a helper of checks/lib.sh, and return its exit code and output.
  local function helper(command, env)
    return util.capture(string.format('%sbash %s %s', env or '', helpers, command))
  end

  local code, out = util.capture('bash ' .. util.shell_quote(FIXTURES .. '/check-helpers/tap.sh'))
  equal(out, 'ok 1 - passes\nnot ok 2 - fails\n# expected a command that fails\n1..2\n',
    'expect and tap_done print TAP')
  equal(code, 1, 'tap_done fails when a check failed')

  code, out = helper('skip_format probe.sh', 'EXTENSION_TEST_FORMAT=mcanouil-typst ')
  equal(code, 77, 'skip_format exits with the skip code')
  equal(out, '# probe.sh does not apply to the typst format\n',
    'the format drops the extension prefix')

  code, out = helper('need no-such-command-8f2c1e')
  equal(out, 'Bail out! no-such-command-8f2c1e is not installed\n', 'need names the missing command')
  equal(code, 1, 'need stops the hook')

  -- Written here because .gitignore excludes HTML files. The closing tag in
  -- the script is text, not the end of the page.
  local deck_path = here .. 'tests/_results/deck.html'
  util.write_file(deck_path, table.concat({
    '<!doctype html>', '<html lang="en">',
    '<head><meta charset="utf-8"><title>Probe target</title></head>',
    '<body>', '<script>var notes = "<body></body>";</script>', '</body>', '</html>', '',
  }, '\n'))
  local text_path = util.shell_quote(deck_path)

  -- A Quarto that fails every command stands for one with no `quarto call axe`.
  local stub = here .. 'tests/_results/stub/quarto'
  write_executable(stub, '#!/bin/sh\nexit 1\n')
  code, out = helper('axe_clean', 'PATH="$PWD/tests/_results/stub:$PATH" EXTENSION_TEST_OUTPUT=' .. text_path .. ' ')
  check(out:find('Bail out! this Quarto has no "quarto call axe"', 1, true) ~= nil and code == 1,
    'axe_clean bails out on a Quarto with no axe', out)
  equal(helper('has ' .. text_path .. " 'Probe target'"), 0, 'has finds a fixed string')
  equal(helper('lacks ' .. text_path .. " 'Probe target'"), 1, 'lacks refuses a string that is there')

  local pdf = 'tests/_results/alt.pdf'
  util.write_file(here .. pdf, '%PDF-1.7\n<< /Alt (A grey rectangle.) >>\n<< /Alt <FEFF00E9> >>\n')
  code, out = helper('pdf_alt_texts ' .. util.shell_quote(here .. pdf))
  equal(out, 'A grey rectangle.\n\195\169\n', 'pdf_alt_texts reads literal and UTF-16 texts')

  local ready = util.capture('command -v node') == 0 and helper('find_browser') == 0
  if ready then
    local probe = util.shell_quote(FIXTURES .. '/check-helpers/probe.js')
    code, out = helper('probe_slides ' .. text_path .. ' ' .. probe .. " title 'last slide'",
      'PROBE_QUERY=?print-pdf PROBE_WINDOW=800,900 ')
    equal(out, 'title last slide ?print-pdf 800\n',
      'probe_slides prints what the probe writes, for the slides, query and window')
    check(not util.read_file(here .. 'tests/_results/deck-probe.html'),
      'probe_slides removes its copy of the deck')
  else
    io.stdout:write('skip probe_slides: it needs node and a Chromium-based browser\n')
  end
end

io.stdout:write('# minimum version\n')

do
  local script = here .. '.github/actions/extension-test/minimum-version.sh'
  local base = here .. 'tests/_results/minimum'

  --- Run the script over a root that holds one manifest for each entry of
  --- `required`. `false` writes a manifest with no `quarto-required`.
  local function minimum(required)
    util.remove_tree(base)
    pandoc.system.make_directory(base, true)
    for index, value in ipairs(required) do
      local text = 'title: Demo\n'
      if value then
        text = text .. 'quarto-required: "' .. value .. '"\n'
      end
      util.write_file(string.format('%s/_extensions/e%d/_extension.yml', base, index), text)
    end
    local code, output = util.capture('bash ' .. util.shell_quote(script) .. ' ' .. util.shell_quote(base))
    util.remove_tree(base)
    return code, util.trim(output)
  end

  local code, output = minimum({ '>=1.9.38' })
  equal(code .. ' ' .. output, '0 1.9.38', 'one extension gives its minimum')
  code, output = minimum({ '>=1.9.38', '>=1.10.2' })
  equal(code .. ' ' .. output, '0 1.10.2', 'two extensions give the higher minimum, compared as numbers')
  code, output = minimum({ '>=1.10.2', '>=1.9.38' })
  equal(code .. ' ' .. output, '0 1.10.2', 'the order of the extensions does not matter')

  code, output = minimum({ '>=1.9.38', false })
  check(code == 1 and output:find('e2/_extension.yml has no quarto-required', 1, true) ~= nil,
    'a missing key is refused and names the manifest', output)
  code, output = minimum({ '^1.9' })
  check(code == 1 and output:find('quarto-required must be >=<version>', 1, true) ~= nil,
    'a range that is not `>=` is refused', output)
  code, output = minimum({})
  check(code == 1 and output:find('no _extension.yml', 1, true) ~= nil, 'a root with no extension is refused', output)
  code, output = minimum({ '>=1.9' })
  check(code == 1 and output:find('quarto-required needs three parts, such as >=1.9.38', 1, true) ~= nil,
    'a two-part version is refused, because no release has that name', output)
end

io.stdout:write('# workflow tag\n')

do
  local base = here .. 'tests/_results/workflow-tag'
  local framework = here .. '_extensions/extension-test'
  local current = tostring(schema._parse_yaml_text(util.read_file(framework .. '/_extension.yml')).version)

  --- A caller of the reusable workflow at `ref`.
  local function caller(ref)
    return 'jobs:\n  test:\n    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@'
      .. ref .. '\n'
  end

  --- Run the case over a repository that holds `files`.
  local function tag_case(files)
    util.remove_tree(base)
    pandoc.system.make_directory(base, true)
    for path, text in pairs(files) do
      util.write_file(base .. '/' .. path, text)
    end
    local cases = {}
    conformance.check_workflow_tag({ root = base, tests = base .. '/tests', extension_dir = framework },
      function(entry) cases[#cases + 1] = entry end)
    util.remove_tree(base)
    local entry = cases[1] or {}
    return #cases, entry, table.concat((entry.diagnostics or {}).warnings or {}, '|')
  end

  local count, entry, warning = tag_case({ ['.github/workflows/test.yml'] = caller('main') })
  equal(count, 1, 'a repository gets one workflow tag case')
  equal(entry.id, 'conformance/workflow-tag', 'the case has its id')
  equal(entry.status, 'pass', 'a different reference is an advisory, not a failure')
  check(warning:find('@main', 1, true) ~= nil and warning:find(current, 1, true) ~= nil,
    'the advisory gives the reference and the version', warning)

  count, entry, warning = tag_case({ ['.github/workflows/test.yaml'] = caller(current) })
  equal(entry.status .. ' ' .. warning, 'pass ', 'the tag of the running version passes with no advisory')

  local installed = 'tests/_extensions/mcanouil/extension-test/_extension.yml'
  count, entry, warning = tag_case({
    ['.github/workflows/test.yml'] = caller('1.2.3'),
    [installed] = 'title: Extension Test\nversion: 1.2.3\n',
  })
  equal(entry.status .. ' ' .. warning, 'pass ', 'the installed runner gives the version, not the one that runs')

  count, entry, warning = tag_case({
    ['.github/workflows/a.yml'] = caller('1.2.3'),
    ['.github/workflows/b.yml'] = 'jobs:\n  test:\n'
      .. '    uses: "mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@1.0.0" # old\n',
    [installed] = 'version: 1.2.3\n',
  })
  check(warning:find('b.yml', 1, true) ~= nil and warning:find('@1.0.0', 1, true) ~= nil
    and warning:find('a.yml', 1, true) == nil, 'only the workflow that differs is named', warning)

  count, entry, warning = tag_case({
    ['.github/workflows/test.yml'] = 'jobs:\n  issue:\n'
      .. '    uses: mcanouil/quarto-extension-test/.github/workflows/extension-test-issue.yml@main\n'
      .. '  test:\n    steps:\n      - uses: mcanouil/quarto-extension-test/.github/actions/extension-test@0.1.0\n',
  })
  check(warning:find('.github/workflows/extension-test-issue.yml@main', 1, true) ~= nil
    and warning:find('.github/actions/extension-test@0.1.0', 1, true) ~= nil,
    'every path of the repository that a workflow uses is checked and named', warning)

  count, entry = tag_case({
    ['.github/workflows/test.yml'] = 'jobs:\n  test:\n    steps:\n      - uses: actions/checkout@v7\n'
      .. '    # uses: mcanouil/quarto-extension-test/.github/workflows/extension-test.yml@main\n',
  })
  equal(entry.status .. ' ' .. tostring(entry.failure and entry.failure.reason), 'skip no-caller',
    'a workflow that does not call the reusable workflow, or only in a comment, gives a skip')
  count, entry = tag_case({})
  equal(entry.status, 'skip', 'a repository with no workflow gives a skip')

  local results = run_fixture('clean', '--layer conformance')
  equal(outcome(results, 'conformance/workflow-tag'), 'skip no-caller', 'the conformance layer runs the workflow tag case')
end

io.stdout:write('# version\n')

do
  local text = util.read_file(here .. '_extensions/extension-test/_extension.yml')
  local parsed = schema._parse_yaml_text(text)
  local pipe = io.popen('quarto pandoc lua ' .. RUNNER .. ' --version')
  local reported = pipe:read('*l')
  pipe:close()
  equal(reported, tostring(parsed.version),
    'the runner reports the version its manifest declares')
end

do
  -- The check above documents the happy path, but it cannot fail on its
  -- own: the real manifest and a hard-coded fallback constant could agree
  -- by coincidence, as they did before this task. Diverging a copy's
  -- manifest from anything real is what makes the check able to fail
  -- whenever the runner stops reading it.
  local marker = 'not-a-real-version-8f2c1e'
  local reported, err = run_with_manifest_version(marker)
  check(reported == marker,
    'the runner reports a manifest version nothing else could produce by coincidence',
    err or reported)
end

io.stdout:write(string.format('\n%d checks, %d failed\n', passed + failed, failed))
io.stdout:flush()
os.exit(failed == 0 and 0 or 1, true)
