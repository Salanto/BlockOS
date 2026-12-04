-- The test harness itself: proves the runner works before there is code to test.
return function(t)
  t.it("the runner checks values", function()
    t.eq(1 + 1, 2)
    t.ok(fs ~= nil, "running inside CraftOS-PC")
  end)

  t.it("the sandbox starts empty", function()
    t.ok(fs.isDir(t.sandbox))
    t.eq(#fs.list(t.sandbox), 0)
  end)
end
