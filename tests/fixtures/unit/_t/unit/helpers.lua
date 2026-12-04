local M = {}

function M.equal(actual, expected, what)
  if actual ~= expected then
    error(string.format('%s: expected %s, got %s', what, tostring(expected), tostring(actual)), 2)
  end
end

function M.module(name)
  return dofile(os.getenv('EXTENSION_TEST_ROOT') .. '/_extensions/unitext/' .. name .. '.lua')
end

return M
