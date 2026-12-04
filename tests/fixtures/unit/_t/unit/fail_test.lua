local helpers = require('helpers')

LEAKED = true

return {
  ['fail-passes'] = function()
    helpers.equal(1, 1, 'one')
  end,
  ['fail-raises'] = function()
    helpers.equal(1, 2, 'sum')
  end,
}
