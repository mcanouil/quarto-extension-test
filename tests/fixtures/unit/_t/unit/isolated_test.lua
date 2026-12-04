return {
  ['isolated-no-leak'] = function()
    assert(LEAKED == nil, 'a global set by another file is visible')
  end,
}
