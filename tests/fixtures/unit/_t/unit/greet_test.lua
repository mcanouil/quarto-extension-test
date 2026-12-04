local helpers = require('helpers')

return {
  ['greet-says-hello'] = function()
    helpers.equal(helpers.module('greet').say('you'), 'Hello, you', 'greeting')
  end,
  ['greet-runs-from-root'] = function()
    local file = io.open('_extensions/unitext/greet.lua', 'r')
    helpers.equal(file ~= nil, true, 'a path relative to the repository root opens')
    file:close()
  end,
}
