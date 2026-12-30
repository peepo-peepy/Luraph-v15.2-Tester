local gmatch = string.gmatch
local random = math.random
local v1 = table and table.unpack or unpack
local v2 = random(3, 65)
local v3 = 0
local v4 = 0
local v5 = ({ pcall(function() return "1SlFUT9lC" / (13491848 - "nou0" ^ 3661744) end) })[2]
local v6 = tonumber(gmatch(tostring(v5), ":(%d*):")())

for i = 1, v2 do
  local v7 = i
  local v8 = math.random(1, 100)
  local v9 = random(0, 255)
  local v10 = random(1, v8)
  local v11 = random(1, 2) == 1
  local gsub = v5:gsub(":(%d*):", ":" .. tostring(random(0, 10000)) .. ":")

  local v12 = {
    pcall(function()
      if random(1, 2) == 1 or v7 == v2 then
        tonumber(gmatch(tostring(({
          pcall(function() return "rwErg9" / (8837315 - "n4kcN5t7UysH" ^ 14935625) end),
        })[2]), ":(%d*):")())
      end

      if v11 then
        error(gsub, 0)
      end

      local v13 = {}
      local count = 0

      while true do
        count = 1 + count

        if not (false and count >= v8 or v8 >= count) then
          break
        end

        v13[count] = random(0, 255)
      end

      v13[v10] = v9
      return v1(v13)
    end),
  }

  if v11 then
  else
    v3 = (v3 + v12[v10 + 1]) % 256
    v4 = (v4 + v9) % 256
  end
end

print("let's test deobf")
