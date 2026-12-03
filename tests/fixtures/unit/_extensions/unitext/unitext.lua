local greet = dofile(quarto.utils.resolve_path('greet.lua'))

return {
  Meta = function(meta)
    meta.greeting = greet.say('world')
    return meta
  end,
}
