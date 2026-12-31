--- Extension Test - The options of the schema that no test document uses.
---
--- An option that no test sets can break without a failed case. This module
--- gives each item that `_schema.yml` declares an id, reads each test document
--- that asserts something, and reports the items that none of them sets to a
--- value other than the default.
---
--- It reads the files only. It never calls `quarto inspect`, so the
--- conformance layer stays fast and needs no staged extension.

local util = require('util')
local schema = require('schema')
local stage = require('stage')
local documents = require('documents')
local frontmatter = require('frontmatter')
local vocabulary = require('vocabulary')

local M = {}

--- Read Markdown with Pandoc, without its warnings.
---
--- The document check reads the same files first, and shows the warnings once.
--- @param text string
--- @return boolean ok
--- @return any document or error
local function read_markdown(text)
  local ok, result
  pandoc.log.silence(function()
    ok, result = pcall(pandoc.read, text, 'markdown')
  end)
  return ok, result
end

--- The keys of a descriptor map, sorted, or nothing when it is not a map.
local function names_of(map)
  return type(map) == 'table' and util.sorted_keys(map) or {}
end

--- The aliases of a descriptor.
--- @param descriptor any
--- @return string[]
local function aliases_of(descriptor)
  local aliases = type(descriptor) == 'table' and descriptor.aliases or nil
  return type(aliases) == 'table' and aliases or {}
end

--- Add the items of a descriptor map, at any depth.
--- @param out table[] list to add to
--- @param descriptors any
--- @param prefix string the start of each id
local function declare(out, descriptors, prefix)
  for _, name in ipairs(names_of(descriptors)) do
    local descriptor = type(descriptors[name]) == 'table' and descriptors[name] or {}
    local id = prefix .. name
    out[#out + 1] = { id = id, default = descriptor.default }
    for _, alias in ipairs(aliases_of(descriptor)) do
      out[#out + 1] = { id = id .. '@' .. tostring(alias), default = descriptor.default }
    end
    while type(descriptor) == 'table' do
      declare(out, descriptor.properties, id .. '.')
      descriptor, id = descriptor.items, id .. '[]'
    end
  end
end

--- Every item that a schema declares.
---
--- A positional argument has no alias, because a call never names it.
--- @param loaded table the loaded schema
--- @return table[] items {id, default}, sorted by id
function M.items(loaded)
  local out = {}
  declare(out, loaded.options, 'options.')
  for _, group in ipairs(names_of(loaded.attributes)) do
    declare(out, loaded.attributes[group], 'attributes.' .. group .. '.')
  end
  for _, class in ipairs(names_of(loaded.classes)) do
    out[#out + 1] = { id = 'classes.' .. class }
  end
  for _, name in ipairs(names_of(loaded.shortcodes)) do
    local entry = type(loaded.shortcodes[name]) == 'table' and loaded.shortcodes[name] or {}
    for index, argument in ipairs(type(entry.arguments) == 'table' and entry.arguments or {}) do
      out[#out + 1] = {
        id = string.format('shortcodes.%s.arguments.%s', name, argument.name or index),
        default = argument.default,
      }
    end
    declare(out, entry.attributes, 'shortcodes.' .. name .. '.attributes.')
  end
  for _, language in ipairs(names_of(loaded.cells)) do
    local entry = loaded.cells[language]
    declare(out, type(entry) == 'table' and entry.options, 'cells.' .. language .. '.')
  end
  for _, format in ipairs(names_of(loaded.formats)) do
    declare(out, loaded.formats[format], 'formats.' .. format .. '.')
  end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

--- Whether a declared type names one of the given types.
local function has_type(declared, wanted)
  for _, name in ipairs(type(declared) == 'table' and declared or { declared }) do
    if wanted[name] then
      return true
    end
  end
  return false
end

local NUMERIC = { number = true, integer = true }

--- A value as text, so that two spellings of one value compare equal.
---
--- An attribute and a shortcode argument are always strings, and a schema can
--- quote the default of a number. A numeric string is read as a number only
--- when the item declares a numeric type, so the version `1.10` stays
--- different from `1.1`.
--- @param value any
--- @param declared any the `type` of the item
--- @return string
local function as_text(value, declared)
  if type(value) == 'table' then
    local parts = {}
    for _, key in ipairs(util.sorted_keys(value)) do
      parts[#parts + 1] = string.format('%q:%s', tostring(key), as_text(value[key], nil))
    end
    return '{' .. table.concat(parts, ',') .. '}'
  end
  local number = type(value) == 'number' and value
    or (type(value) == 'string' and has_type(declared, NUMERIC) and tonumber(value))
  if number then
    return string.format('%q', tostring(math.tointeger(number) or number))
  end
  return string.format('%q', tostring(value))
end

--- The descriptor that a key of a document names, and its id.
---
--- The validator accepts a hyphen for an underscore and the reverse, so the
--- exact spellings are tried first, then the other ones.
--- @param key string
--- @param descriptors table
--- @return string|nil id the declared name, with `@<alias>` for an alias
--- @return string|nil name the declared name
local function resolve(key, descriptors)
  local function exact(name) return name end
  local function hyphenated(name) return (name:gsub('_', '-')) end
  for _, spelling in ipairs({ exact, hyphenated }) do
    for _, name in ipairs(util.sorted_keys(descriptors)) do
      if spelling(name) == spelling(key) then
        return name, name
      end
    end
    for _, name in ipairs(util.sorted_keys(descriptors)) do
      for _, alias in ipairs(aliases_of(descriptors[name])) do
        if spelling(tostring(alias)) == spelling(key) then
          return name .. '@' .. tostring(alias), name
        end
      end
    end
  end
  return nil, nil
end

--- Record that an item is used.
--- @param found table<string, true|table<string, true>>
--- @param id string
--- @param where true|string `true` for the whole document, or a format
local function add(found, id, where)
  if where == true then
    found[id] = true
  elseif found[id] ~= true then
    found[id] = found[id] or {}
    found[id][where] = true
  end
end

local mark

--- Record what a value sets inside an item.
--- @param value any
--- @param descriptor table
--- @param path string the id of the item, without an alias
--- @param where true|string
--- @param found table
--- @return boolean whether the value holds anything other than defaults
local function mark_inside(value, descriptor, path, where, found)
  if type(value) ~= 'table' then
    return true
  end
  if #value > 0 then
    local items = type(descriptor.items) == 'table' and descriptor.items or {}
    for _, item in ipairs(value) do
      mark_inside(item, items, path .. '[]', where, found)
    end
    return true
  end
  local properties = type(descriptor.properties) == 'table' and descriptor.properties or {}
  return mark(value, properties, path .. '.', where, found)
end

--- Record the items that a map of values sets.
--- @param values table
--- @param descriptors any
--- @param prefix string the start of each id
--- @param where true|string
--- @param found table
--- @return boolean whether a key is undeclared, or is set to another value than its default
mark = function(values, descriptors, prefix, where, found)
  descriptors = type(descriptors) == 'table' and descriptors or {}
  local any = false
  for _, key in ipairs(util.sorted_keys(values)) do
    local value = values[key]
    local id, name = resolve(tostring(key), descriptors)
    if not id then
      any = true
    else
      local descriptor = type(descriptors[name]) == 'table' and descriptors[name] or {}
      local default = descriptor.default
      if default == nil or as_text(value, descriptor.type) ~= as_text(default, descriptor.type) then
        if mark_inside(value, descriptor, prefix .. name, where, found) or default ~= nil then
          add(found, prefix .. id, where)
          any = true
        end
      end
    end
  end
  return any
end

--- Split a document into the text for Pandoc, its prose, and its code cells.
---
--- Pandoc does not know the `{python}` fence of a code cell: it reads the cell
--- as inline code, and the lines after a blank line as Markdown. Each such
--- fence loses its header here, and the cell is returned on its own.
--- @param body string the document without its front matter
--- @return string markdown the text that Pandoc can read
--- @return string prose the text with an empty line for each line of a code block
--- @return table[] cells {language, lines}
local function split_code(body)
  local markdown, prose, cells = {}, {}, {}
  local fence
  for _, line in ipairs(util.lines(body)) do
    line = line:gsub('\r$', '')
    local bare = line:gsub('^[%s>]+', '')
    if fence then
      local ticks = bare:match('^(' .. fence.character .. '+)%s*$')
      if ticks and #ticks >= fence.length then
        fence = nil
      elseif fence.cell then
        fence.cell.lines[#fence.cell.lines + 1] = bare
      end
      prose[#prose + 1] = ''
    else
      local item = bare:gsub('^[%-%*%+]%s+', ''):gsub('^%d+[%.%)]%s+', '')
      local ticks, info = item:match('^(```+)%s*([^`]*)$')
      if not ticks then
        ticks, info = item:match('^(~~~+)%s*(.*)$')
      end
      if ticks then
        fence = { character = ticks:sub(1, 1), length = #ticks }
        local language = info:match('^{+([%w_][%w_%-]*)')
        if language then
          line = line:sub(1, #line - #item) .. ticks
          if not info:match('^{{') then
            fence.cell = { language = language, lines = {} }
            cells[#cells + 1] = fence.cell
          end
        end
      end
      prose[#prose + 1] = ticks and '' or line
    end
    markdown[#markdown + 1] = line
  end
  return table.concat(markdown, '\n') .. '\n', table.concat(prose, '\n') .. '\n', cells
end

--- Remove each inline code span, and keep a run of backticks that no other closes.
--- @param text string
--- @return string
local function without_inline_code(text)
  local out, position = {}, 1
  while true do
    local first, last = text:find('`+', position)
    if not first then
      break
    end
    local limit = text:find('\n%s*\n', last + 1) or #text + 1
    local from, close_first, close_last = last + 1, nil, nil
    if text:sub(first - 1, first - 1) ~= '\\' then
      repeat
        close_first, close_last = text:find('`+', from)
        from = (close_last or limit) + 1
      until not close_first or close_first >= limit or close_last - close_first == last - first
    end
    if close_first and close_first < limit then
      out[#out + 1] = text:sub(position, first - 1) .. ' '
      position = close_last + 1
    else
      out[#out + 1] = text:sub(position, last)
      position = last + 1
    end
  end
  return table.concat(out) .. text:sub(position)
end

local read_call

--- Read one word of a shortcode call.
--- @param text string
--- @param position integer
--- @param calls table[] list that a nested call is added to
--- @return string|nil value nil when the word does not end
--- @return integer|nil position the position after the word
local function read_word(text, position, calls)
  local quote = text:sub(position, position)
  if quote == '"' or quote == "'" then
    local out = {}
    position = position + 1
    while position <= #text do
      local character = text:sub(position, position)
      if character == quote then
        return table.concat(out), position + 1
      end
      if character == '\\' then
        position = position + 1
        character = text:sub(position, position)
      end
      out[#out + 1] = character
      position = position + 1
    end
    return nil, nil
  end
  if text:sub(position, position + 2) == '{{<' then
    local after = read_call(text, position + 3, calls)
    return after and text:sub(position, after - 1), after
  end
  local word = text:match('^%S*', position)
  local stop = word:find('>}}', 1, true)
  word = stop and word:sub(1, stop - 1) or word
  return word, position + #word
end

--- Read a shortcode call, from the position after its `{{<`.
--- @param text string
--- @param position integer
--- @param calls table[] list that the call is added to
--- @return integer|nil position the position after its `>}}`, nil when it does not end
read_call = function(text, position, calls)
  local call = { args = {}, attributes = {} }
  while true do
    position = text:find('%S', position)
    if not position then
      return nil
    end
    if text:sub(position, position + 2) == '>}}' then
      if call.name then
        calls[#calls + 1] = call
      end
      return position + 3
    end
    local key, after_key = text:match('^([%a_][%w_.:%-]*)=()', position)
    local value, after = read_word(text, after_key or position, calls)
    if not value then
      return nil
    end
    position = after
    if key then
      call.attributes[key] = value
    elseif not call.name then
      call.name = value
    else
      call.args[#call.args + 1] = value
    end
  end
end

--- The shortcode calls of a text, without the ones that are examples: in a
--- code block, in inline code, in an HTML comment, or in the escaped form
--- `{{{< name >}}}`.
---
--- Pandoc does not parse a shortcode, so the calls are read from the source.
--- @param text string a document without its front matter
--- @return table[] calls {name, args, attributes}
function M.shortcode_calls(text)
  local _, prose = split_code(text)
  prose = without_inline_code(prose):gsub('<!%-%-.-%-%->', ' '):gsub('{{{+<.->}}}+', ' ')
  local calls, position = {}, 1
  while true do
    local _, last = prose:find('{{<', position, true)
    if not last then
      return calls
    end
    position = read_call(prose, last + 1, calls) or last + 1
  end
end

--- Record the items that the shortcode calls of a document set.
local function mark_calls(body, loaded, found)
  for _, call in ipairs(M.shortcode_calls(body)) do
    local entry = loaded.shortcodes and loaded.shortcodes[call.name]
    if type(entry) == 'table' then
      local prefix = 'shortcodes.' .. call.name
      for index, argument in ipairs(type(entry.arguments) == 'table' and entry.arguments or {}) do
        local name = tostring(argument.name or index)
        mark({ [name] = call.args[index] }, { [name] = { type = argument.type, default = argument.default } },
          prefix .. '.arguments.', true, found)
      end
      mark(call.attributes, entry.attributes, prefix .. '.attributes.', true, found)
    end
  end
end

--- Record the classes and the attributes of each element.
---
--- The groups of an element, and their order, are those of `validate_element`
--- of the validator: its classes, the prefix of its identifier, its type, then
--- `_any`. The first group that declares an attribute owns it.
local function mark_elements(blocks, loaded, found)
  local groups = {}
  for _, group in ipairs(names_of(loaded.attributes)) do
    groups[group:lower()] = group
  end
  local function visit(element)
    if not element.attr then
      return
    end
    local owners = {}
    for _, class in ipairs(element.classes) do
      if loaded.classes and loaded.classes[class] ~= nil then
        add(found, 'classes.' .. class, true)
      end
      owners[#owners + 1] = class
    end
    owners[#owners + 1] = element.identifier:match('^([^-]+)%-')
    owners[#owners + 1] = element.tag
    owners[#owners + 1] = '_any'
    for key, value in pairs(element.attributes) do
      for _, owner in ipairs(owners) do
        local group = groups[owner:lower()]
        if group and resolve(key, loaded.attributes[group]) then
          mark({ [key] = value }, loaded.attributes[group], 'attributes.' .. group .. '.', true, found)
          break
        end
      end
    end
  end
  blocks:walk({ Block = visit, Inline = visit })
end

--- Record the comment-pipe options of the code cells.
---
--- The comment characters depend on the language, such as `#|` for Python and
--- `//|` for Typst, so each of them is accepted.
--- @return string|nil error when the options of a cell are not valid YAML
local function mark_cells(cells, loaded, found)
  local declared = {}
  for _, language in ipairs(names_of(loaded.cells)) do
    declared[language:lower()] = language
  end
  for _, cell in ipairs(cells) do
    local language = declared[cell.language:lower()]
    local entry = language and loaded.cells[language]
    if type(entry) == 'table' then
      local lines = {}
      for _, line in ipairs(cell.lines) do
        local option = line:match('^[#/%%;%-]+|%s?(.*)$')
        if not option then
          break
        end
        lines[#lines + 1] = option
      end
      local values, err = schema._parse_yaml_text(table.concat(lines, '\n'))
      if not values then
        return string.format('the options of a `%s` cell: %s', cell.language, tostring(err))
      end
      mark(values, entry.options, 'cells.' .. language .. '.', true, found)
    end
  end
  return nil
end

--- The formats that a document names, in `format` or in `_quarto.tests`.
---
--- They come from Pandoc, because the YAML reader of the runner drops a key
--- with no value, such as `typst:`.
--- @param meta table Pandoc metadata
--- @param names table<string, true> set to add to
local function add_formats(meta, names)
  local function keys(value)
    if pandoc.utils.type(value) == 'table' then
      for name in pairs(value) do
        names[name] = name ~= 'run' or nil
      end
    end
  end
  if pandoc.utils.type(meta.format) == 'Inlines' then
    names[pandoc.utils.stringify(meta.format)] = true
  end
  keys(meta.format)
  if pandoc.utils.type(meta._quarto) == 'table' then
    keys(meta._quarto.tests)
  end
end

--- The items that a document sets to a value other than the default.
--- @param text string the document
--- @param name string the extension name
--- @param loaded table the loaded schema
--- @param formats table<string, true>|nil formats that the project of the document names
--- @return table<string, true|table<string, true>>|nil found by id: `true`, or the formats under which it is set
--- @return string|nil error when the document cannot be read
function M.uses(text, name, loaded, formats)
  local source = frontmatter.parse(text)
  if source.err then
    return nil, source.err
  end
  local meta = source.meta or {}
  local markdown, _, cells = split_code(source.body)
  local ok, doc = read_markdown(source.header .. markdown)
  if not ok then
    return nil, tostring(doc)
  end

  local found = {}
  local function mark_options(block, where)
    local values
    if loaded.optionsKey then
      values = block[loaded.optionsKey]
    else
      values = type(block.extensions) == 'table' and block.extensions[name] or nil
    end
    if type(values) == 'table' then
      mark(values, loaded.options, 'options.', where, found)
    end
  end
  mark_options(meta, true)
  local blocks = type(meta.format) == 'table' and meta.format or {}
  for _, format in ipairs(util.sorted_keys(blocks)) do
    if type(blocks[format]) == 'table' then
      mark_options(blocks[format], format)
    end
  end

  local named = {}
  for format in pairs(formats or {}) do
    named[format] = true
  end
  add_formats(doc.meta, named)
  for _, format in ipairs(names_of(loaded.formats)) do
    local prefix = 'formats.' .. format .. '.'
    if type(blocks[format]) == 'table' then
      mark(blocks[format], loaded.formats[format], prefix, format, found)
    end
    if named[format] then
      mark(meta, loaded.formats[format], prefix, format, found)
    end
  end

  mark_elements(doc.blocks, loaded, found)
  mark_calls(source.body, loaded, found)
  local err = mark_cells(cells, loaded, found)
  if err then
    return nil, err
  end
  return found, nil
end

--- The formats with a pattern that must match the output.
--- @param spec table from `frontmatter.spec`
--- @return table<string, true>
local function asserting_formats(spec)
  local formats = {}
  for _, entry in ipairs(spec.formats) do
    for _, assertion in ipairs(entry.assertions) do
      local must = type(assertion.value) == 'table' and assertion.value[1] or nil
      if assertion.class == 'executed' and assertion.key:match('^ensure%w*RegexMatches$')
        and type(must) == 'table' and type(must[1]) == 'string' then
        formats[entry.name] = true
      end
    end
  end
  return formats
end

--- Whether a document sets the check hook itself.
--- @param own_run any the `run.extension-test` block of its own front matter
--- @return boolean
local function sets_check(own_run)
  return type(own_run) == 'table' and type(own_run.check) == 'string' and own_run.check:match('%S') ~= nil
end

--- Whether a document asserts something about its output.
--- @param spec table from `frontmatter.spec`
--- @param own_run any the `run.extension-test` block of the file's own front matter
--- @return boolean
function M.asserts(spec, own_run)
  return next(asserting_formats(spec)) ~= nil or sets_check(own_run)
end

--- The project file of a directory, relative to the tests directory.
--- @param tests string
--- @param directory string
--- @return string|nil
local function project_file(tests, directory)
  for _, name in ipairs(stage.PROJECT_FILES) do
    local relative = directory .. '/' .. name
    if util.exists(util.join(tests, relative)) then
      return relative
    end
  end
  return nil
end

--- Group the test documents by the render that shows them.
---
--- A document outside a project case is a group of its own. A project case is
--- one group, and its assertions are those of `index.qmd` merged with the
--- project file, as the render layer reads them.
--- @param tests string|nil
--- @return table[] groups {leads, sources, project}
local function group_documents(tests)
  local groups, projects = {}, {}
  for _, relative in ipairs(type(tests) == 'string' and documents.collect(tests) or {}) do
    local file, directory
    for slash in relative:gmatch('()/') do
      directory = relative:sub(1, slash - 1)
      file = project_file(tests, directory)
      if file then
        break
      end
    end
    if not file then
      groups[#groups + 1] = { leads = { relative }, sources = { relative } }
    else
      local group = projects[file]
      if not group then
        group = { leads = {}, sources = { file }, project = directory }
        projects[file] = group
        groups[#groups + 1] = group
      end
      group.sources[#group.sources + 1] = relative
      if relative == directory .. '/index.qmd' then
        group.leads = { file, relative }
      end
    end
  end
  return groups
end

--- What a group of documents asserts.
--- @param leads string[] the documents that carry the `_quarto.tests` block
--- @param read function(relative) -> string
--- @return table|nil result {formats = asserting formats, all = whether a check runs, named = formats}
--- @return string|nil note why a document cannot be read
local function judge(leads, read)
  local result = { formats = {}, all = false, named = {} }
  for _, relative in ipairs(leads) do
    local source = frontmatter.parse(read(relative))
    local ok, doc = read_markdown(source.header)
    if source.err or not ok then
      return nil, string.format('`%s` cannot be read (%s)', relative, source.err or tostring(doc))
    end
    local quarto = source.meta and source.meta._quarto
    local spec, problem = frontmatter.spec(type(quarto) == 'table' and quarto.tests or nil)
    if problem or documents.expects_error(doc.meta) or frontmatter.skip_reason(spec.run) then
      return nil, nil
    end
    add_formats(doc.meta, result.named)
    for format in pairs(asserting_formats(spec)) do
      result.formats[format] = true
    end
    result.all = result.all or sets_check(spec.run['extension-test'])
  end
  if not result.all and next(result.formats) == nil then
    return nil, nil
  end
  return result, nil
end

--- Whether a use counts for a group.
--- @param where true|table<string, true> from `M.uses`
--- @param result table from `judge`
--- @return boolean
local function counts(where, result)
  if where == true or result.all then
    return true
  end
  for format in pairs(where) do
    if result.formats[format] then
      return true
    end
  end
  return false
end

--- Find the documents that cover each item.
--- @param ext table {name, schema}
--- @param tests string
--- @param covered table<string, string[]> the documents by item id, to add to
--- @return string[] notes what the check could not read
local function find_cover(ext, tests, covered)
  local notes = {}
  local function read(relative)
    local text = util.read_file(util.join(tests, relative)) or ''
    if relative:match('%.ya?ml$') then
      return '---\n' .. text:gsub('^\239\187\191', ''):gsub('^%s*%-%-%-[ \t]*\r?\n', '') .. '\n---\n'
    end
    return text
  end
  for _, group in ipairs(group_documents(tests)) do
    if #group.leads == 0 then
      notes[#notes + 1] = string.format('the project `%s` has no `index.qmd`, so it covers nothing', group.project)
    else
      local result, note = judge(group.leads, read)
      notes[#notes + 1] = note
      for _, relative in ipairs(result and group.sources or {}) do
        local found, err = M.uses(read(relative), ext.name, ext.schema, result.named)
        if err then
          notes[#notes + 1] = string.format('`%s` cannot be read (%s)', relative, err)
        end
        for id, where in pairs(found or {}) do
          if covered[id] and counts(where, result) then
            covered[id][#covered[id] + 1] = relative
          end
        end
      end
    end
  end
  return notes
end

--- Read `coverage` from the project file of the tests directory.
--- @param tests string|nil
--- @param descriptors table the options of `test-schema.yml`
--- @return table settings {exempt, problem, note}
function M.settings(tests, descriptors)
  for _, name in ipairs(type(tests) == 'string' and stage.PROJECT_FILES or {}) do
    local text = util.read_file(util.join(tests, name))
    if text then
      local parsed, err = schema._parse_yaml_text(text)
      if not parsed then
        return { exempt = {}, note = string.format('`%s` cannot be read (%s), so no exemption applies', name, err) }
      end
      local declared = frontmatter.own_options(parsed).coverage
      local settings, problem = frontmatter.options({ ['extension-test'] = { coverage = declared } }, descriptors, name)
      local coverage = type(settings.coverage) == 'table' and settings.coverage or {}
      if not problem then
        -- The validator gives only a warning for an unknown key of a nested map.
        for _, key in ipairs(util.sorted_keys(coverage)) do
          if key ~= 'exempt' then
            problem = string.format('`coverage.%s` is not a key of `coverage`, which has `exempt` only', key)
          end
        end
      end
      return { exempt = coverage.exempt or {}, problem = problem }
    end
  end
  return { exempt = {} }
end

--- A list of ids for a message.
local function quoted(ids)
  return '`' .. table.concat(ids, '`, `') .. '`'
end

--- Check that a test document uses each item of one extension.
--- @param ext table {name, schema}
--- @param tests string the tests directory
--- @param settings table from `M.settings`, with the ids of every extension of
---   the repository in `known`, because the exemptions are one map for all of them
--- @param emit function(case)
function M.check(ext, tests, settings, emit)
  local id = 'conformance/coverage/' .. ext.name
  local entry = { id = id, layer = 'conformance', status = 'pass' }
  local function finish(status, reason, message)
    entry.status = status
    entry.failure = { stage = 'conformance', reason = reason, message = message }
    emit(entry)
  end

  if type(ext.schema) ~= 'table' then
    finish('skip', 'no-usable-schema', 'no v2 `_schema.yml` to read the items from')
    return
  end
  if settings.problem then
    finish('fail', 'options-invalid', settings.problem)
    return
  end

  local items, covered = M.items(ext.schema), {}
  for _, item in ipairs(items) do
    covered[item.id] = {}
  end
  local notes = find_cover(ext, tests, covered)
  notes[#notes + 1] = settings.note
  if #items > 0 then
    entry.coverage = covered
  end

  local missing, stale, defects = {}, {}, {}
  for _, item in ipairs(items) do
    if #covered[item.id] == 0 and settings.exempt[item.id] == nil then
      missing[#missing + 1] = item.id
    end
  end
  for _, exempted in ipairs(util.sorted_keys(settings.exempt)) do
    if not covered[exempted] then
      if not (settings.known or {})[exempted] then
        stale[#stale + 1] = string.format('`%s` is exempt, and the schema does not declare it', exempted)
      end
    elseif #covered[exempted] > 0 then
      stale[#stale + 1] = string.format('`%s` is exempt, and `%s` covers it', exempted, covered[exempted][1])
    elseif tostring(settings.exempt[exempted]):match('^defect:') then
      defects[#defects + 1] = string.format('`%s` is not tested, %s', exempted, settings.exempt[exempted])
    end
  end

  local messages = {}
  if #stale > 0 then
    messages[#messages + 1] = table.concat(stale, '; ')
  end
  if #missing > 0 then
    messages[#messages + 1] = 'no test document that asserts something sets ' .. quoted(missing)
      .. ' to a value other than the default'
  end
  if #messages > 0 then
    for _, note in ipairs(notes) do
      messages[#messages + 1] = note
    end
    finish('fail', #stale > 0 and 'stale-exemption' or 'not-covered', table.concat(messages, '; '))
  else
    emit(entry)
  end
  if #defects > 0 then
    emit({
      id = id .. '/defect',
      layer = 'conformance',
      status = 'pass',
      diagnostics = { warnings = defects, errors = {} },
    })
  end
end

return M
