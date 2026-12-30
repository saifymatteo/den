-- The replies of the script. A module of its own, so that every test with this provider also proves that a
-- bundled extension finds its modules.
return function(path) return den.json.decode(den.fs.read(path)) end
