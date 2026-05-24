local my_lib = {}

function my_lib.greet(name)
    return "Hello, " .. (name or "world") .. "!"
end

return my_lib
