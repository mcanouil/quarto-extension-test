--- Extension Test - Run shell commands, several at a time.
---
--- Every command runs in an `sh` of its own for any number of jobs, so its
--- exit code and its output do not depend on that number.

local util = require('util')

local M = {}

local NO_STATUS = 'the render job wrote no status'

--- The files of one job.
--- @param dir string
--- @param index integer
--- @return table paths {script, output, status}
local function job_paths(dir, index)
  local stem = util.join(dir, 'job-' .. index)
  return { script = stem .. '.sh', output = stem .. '.out', status = stem .. '.status' }
end

--- The script of one job.
---
--- The command runs in a child `sh`, so a command that is killed leaves the
--- script alive to write the status. `xargs` starts no more jobs once a script
--- dies from a signal, so the script also always exits 0.
--- @param command string
--- @param paths table
--- @return string
local function job_script(command, paths)
  return table.concat({
    'exec > ' .. util.shell_quote(paths.output) .. ' 2>&1',
    'started=$(date +%s)',
    'sh -c ' .. util.shell_quote(command) .. ' < /dev/null',
    'code=$?',
    'printf \'%s %s\\n\' "$code" "$(($(date +%s) - started))" > ' .. util.shell_quote(paths.status),
    'exit 0',
    '',
  }, '\n')
end

--- Read what one job left behind.
---
--- A job with no status, or with half of one, did not finish, so it fails.
--- @param paths table
--- @param causes string[] what went wrong around the job, shown if it failed
--- @return table result {code, output, elapsed}
local function job_result(paths, causes)
  local output = util.read_file(paths.output) or ''
  local code, elapsed = (util.read_file(paths.status) or ''):match('^(%d+) (%d+)\n$')
  if code then
    return { code = math.tointeger(code), output = output, elapsed = math.tointeger(elapsed) }
  end
  if output ~= '' and output:sub(-1) ~= '\n' then
    output = output .. '\n'
  end
  local lines = { output .. NO_STATUS, table.unpack(causes) }
  return { code = 1, output = table.concat(lines, '\n'), elapsed = 0 }
end

--- Run one command and wait for it.
---
--- `exit $?` keeps the outer shell from replacing itself with the command, so
--- a killed command gives the same code here as in a job script.
--- @param command string
--- @return table result {code, output, elapsed}
local function run_one(command)
  local started = os.time()
  local code, output = util.capture('( sh -c ' .. util.shell_quote(command) .. '; exit $? )')
  return { code = code, output = output, elapsed = os.time() - started }
end

--- Run commands, at most `jobs` at a time.
--- @param commands string[] shell command lines
--- @param jobs integer
--- @param dir string directory for the job files, used with more than one job
--- @return table[] results {code, output, elapsed}, in the order of `commands`
function M.run(commands, jobs, dir)
  local results = {}
  if jobs == 1 then
    for index, command in ipairs(commands) do
      results[index] = run_one(command)
    end
    return results
  end

  local scripts, all, script_errors = {}, {}, {}
  for index, command in ipairs(commands) do
    local paths = job_paths(dir, index)
    -- A file left by an interrupted run must not pass for the work of this one.
    for _, path in pairs(paths) do
      os.remove(path)
    end
    local _, script_error = util.write_file(paths.script, job_script(command, paths))
    script_errors[index] = script_error
    all[index] = paths
    scripts[index] = paths.script .. '\0'
  end

  local list = util.join(dir, 'jobs.list')
  local _, list_error = util.write_file(list, table.concat(scripts))
  local code, output = util.capture(string.format('xargs -0 -n 1 -P %d sh < %s', jobs, util.shell_quote(list)))
  os.remove(list)

  for index, paths in ipairs(all) do
    local causes = {}
    causes[#causes + 1] = script_errors[index]
    causes[#causes + 1] = list_error
    if code ~= 0 or output ~= '' then
      causes[#causes + 1] = string.format('xargs exited %d: %s', code, util.trim(output))
    end
    results[index] = job_result(paths, causes)
    for _, path in pairs(paths) do
      os.remove(path)
    end
  end
  return results
end

return M
