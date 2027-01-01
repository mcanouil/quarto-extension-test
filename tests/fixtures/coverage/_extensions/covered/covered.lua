--- Write the options of the extension into the page.
return {
  {
    Pandoc = function(doc)
      local options = (doc.meta.extensions or {}).covered or {}
      for _, name in ipairs({ 'enabled', 'size' }) do
        if options[name] ~= nil then
          local value = type(options[name]) == 'boolean' and tostring(options[name])
            or pandoc.utils.stringify(options[name])
          doc.blocks:insert(pandoc.Para({ pandoc.Str('covered-' .. name .. '-' .. value) }))
        end
      end
      return doc
    end,
  },
}
