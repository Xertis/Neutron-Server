local server_echo = import "lib/flow/server_echo"
local protocol = import "net/protocol/protocol"
local chunks_manager = import "core/sandbox/managers/chunks"

local global_block = _G["block"]
PACK_ENV["block"] = {
    set = global_block.set,
    set_rotation = global_block.set_rotation,
    set_states = global_block.set_states,
    set_user_bits = global_block.set_user_bits,
    set_variant = global_block.set_variant
}
setmetatable(PACK_ENV["block"], {
    __index = function(t, key)
        local val = rawget(t, key)
        if val ~= nil then
            return val
        end
        return global_block[key]
    end
})

local to_update = {}
local function update(x, y, z)
    local key = x .. "|" .. y .. "|" .. z

    if not to_update[key] then
        to_update[key] = {x, y, z}
    end
end

events.on("server:main_tick", function()
    if not next(to_update) then return end

    local pending = to_update
    to_update = {}

    for _, pos in pairs(pending) do
        local x, y, z = pos[1], pos[2], pos[3]
        local id = block.get(x, y, z)

        if id ~= -1 then
            local data = {
                block = {
                    pos = { x = x, y = y, z = z },
                    state = block.get_states(x, y, z),
                    id = id
                },
                pid = -1
            }

            local buffer = protocol.create_databuffer()
            buffer:put_packet(protocol.build_packet("server", protocol.ServerMsg.BlockChanged, data))

            local ch_x, ch_z = math.floor(x / 16), math.floor(z / 16)

            server_echo.put_event(
                function(client)
                    if client.active ~= true then return end

                    if not chunks_manager.is_loaded(client.player, ch_x, ch_z) then
                        return
                    end

                    if not client:interceptor_process(protocol.ServerMsg.BlockChanged, data) then
                        return
                    end

                    client:queue_response(buffer.bytes)
                end
            )
        end
    end
end)

local set = block.set
function global_block.set(x, y, z, id, states, noupdate)
    set(x, y, z, id, states, noupdate)
    update(x, y, z)
end

local set_rot = block.set_rotation
function global_block.set_rotation(x, y, z, rot)
    local ox, oy, oz = block.seek_origin(x, y, z)
    set_rot(ox, oy, oz, rot)
	update(ox, oy, oz)
end

local set_states = block.set_states
function global_block.set_states(x, y, z, states)
    set_states(x, y, z, states)
	update(x, y, z)
end

local set_bits = block.set_user_bits
function global_block.set_user_bits(x, y, z, o, b, v)
    local ox, oy, oz = block.seek_origin(x, y, z)
    set_bits(ox, oy, oz, o, b, v)
	update(ox, oy, oz)
end

local set_variant = block.set_variant
function global_block.set_variant(x, y, z, var)
    local ox, oy, oz = block.seek_origin(x, y, z)
    local r = set_variant(ox, oy, oz, var)
    update(ox, oy, oz)

	return r
end
