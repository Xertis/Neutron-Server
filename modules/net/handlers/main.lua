local protocol = import "net/protocol/protocol"
local switcher = import "lib/flow/switcher"
local sandbox = import "core/sandbox/methods"
local inventories_manager = import "core/sandbox/managers/inventories"
local account_manager = import "core/accounts/methods"
local chat = import "core/sandbox/chat/chat"
local timeout_executor = import "lib/flow/timeout_executor"
local echo = import "lib/flow/server_echo"
local api_events = import "api/v2/events"
local api_env = import "api/v2/env"
local entities_manager = import "core/sandbox/managers/entities"
local chunks_manager = import "core/sandbox/managers/chunks"
local lib = import "lib/utils/min"
local mfsm = import "lib/flow/multifsm"
local perform_task = import "lib/flow/perform_task"
local content_loader = import "init/content_loader"

local hashed_packs = nil

local InventoryController = import "core/sandbox/classes/inventory_controller"

local player_inventory_controller = InventoryController.new(
    "server:modules/core/sandbox/controllers/player_inventory.lua")

local content_menu_controller = InventoryController.new(
    "server:modules/core/sandbox/controllers/content_menu.lua")

player_inventory_controller:add_global_variable("IS_HEADLESS", IS_HEADLESS)
content_menu_controller:add_global_variable("IS_HEADLESS", IS_HEADLESS)

local handlers = {}
local fsm = {
    general_fsm = mfsm.new(),
    status_fsm = mfsm.new(),
    joining_fsm = mfsm.new(),
    content_request_fsm = mfsm.new(),
}

local actions = {}

local function get_pack_info(pack_id)
    local cache_info = content_loader.get_pack_info(pack_id)
    cache_info.version = pack.get_info(pack_id).version
    return cache_info
end

local function check_mods(hashes)
    local server_packs = pack.get_installed()
    local plugins = CONFIG.game.plugins
    table.filter(server_packs, function(_, pack_name)
        return pack_name ~= "server" and not table.has(plugins, pack_name)
    end)

    if not hashed_packs then
        hashed_packs = {}
        for _, pack_name in ipairs(server_packs) do
            hashed_packs[pack_name] = lib.hash.hash_pack(pack_name)
        end
    end

    local client_mods = {}
    for _, hash in ipairs(hashes) do
        if (client_mods[hash.pack] == nil) then
            client_mods[hash.pack] = {}
        end
        table.insert(client_mods[hash.pack], hash.hash)
    end

    local incorrect_messages = {}
    local content_hash_indexes = {}
    local missing_packs = {}
    local counter = 1

    for _, pack_name in ipairs(server_packs) do
        if not client_mods[pack_name] then
            if (CONFIG.content_loader.enabled == true) then
                missing_packs[pack_name] = get_pack_info(pack_name)
            end
            table.insert(incorrect_messages, string.format("\n%s. %s (missing)", counter, pack_name))
            counter = counter + 1
        elseif not CONFIG.server.shallow_dev_mode then
            local server_hash = hashed_packs[pack_name]
            local found = false

            for index, client_hash in ipairs(client_mods[pack_name]) do
                if (server_hash == client_hash) then
                    content_hash_indexes[pack_name] = index
                    found = true
                    break
                end
            end

            if found == false then
                if (CONFIG.content_loader.enabled == true) then
                    missing_packs[pack_name] = get_pack_info(pack_name)
                end
                table.insert(incorrect_messages, string.format("\n%s. %s (hash mismatch)", counter, pack_name))
                counter = counter + 1
            end

            client_mods[pack_name] = nil
        else
            local server_hash = hashed_packs[pack_name]
            for index, client_hash in ipairs(client_mods[pack_name]) do
                if (server_hash == client_hash) then
                    content_hash_indexes[pack_name] = index
                    break
                end
            end
            client_mods[pack_name] = nil
        end
    end

    for pack_name, _ in pairs(client_mods) do
        table.insert(incorrect_messages, string.format("\n%s. %s (extra)", counter, pack_name))
        logger.log(string.format('Client has extra pack "%s" in shallow_dev_mode', pack_name), '!')
        counter = counter + 1
    end

    local error_message = table.concat(incorrect_messages)
    return error_message == '', error_message, content_hash_indexes, missing_packs
end

function actions.Disconnect(client, reason, missing_packs)
    reason = reason or "No reason"

    logger.log("Aborted message: " .. reason, 'W')

    local download_content = {
        allowed = CONFIG.content_loader.enabled
    }
    if (CONFIG.content_loader.enabled) then
        download_content.missing_packs = missing_packs
    end

    client:push_packet(protocol.ServerMsg.Disconnect, {
        reason = reason,
        download_content = json.tostring(download_content)
    })
    client:kick()
end

--- FSM

fsm.general_fsm:add_state("idle", {
    on_event = function(client, event)
        if event.packet_type == protocol.ClientMsg.HandShake then
            fsm.joining_fsm:set_data(client, "handshake", event)

            if event.next_state == protocol.States.Status then
                fsm.status_fsm:set_data(client, "friends_list", event.friends_list)
                fsm.status_fsm:transition_to(client, "awaiting_status_request")
                return "status"
            end

            if event.next_state == protocol.States.Login then
                fsm.joining_fsm:transition_to(client, "awaiting_join_game")
                return "joining"
            end
        elseif event.packet_type == protocol.ClientMsg.ContentRequest then
            if (CONFIG.content_loader.enabled == false) then
                return
            end
            if event.next_state == 1 then
                client.ping.last_upd = time.uptime()
            elseif event.next_state == 0 then
                content_loader.register_client(client, event.content_list)
            end
            fsm.content_request_fsm:transition_to(client, "content_request")
        end
    end
})

fsm.general_fsm:add_state("status", {
    on_event = function(client, event)
        fsm.status_fsm:handle_event(client, event)
    end
})

fsm.general_fsm:add_state("joining", {
    on_event = function(client, event)
        fsm.joining_fsm:handle_event(client, event)
    end
})

fsm.content_request_fsm:add_state("awaiting_content_request", {
    on_event = function (client, event)
        if event.packet_type == protocol.ClientMsg.ContentRequest then
            return "content_request"
        end
    end,
})

fsm.content_request_fsm:add_state("content_request", {
    on_enter = function (client, event)
        local byte_array = content_loader.get_bytes(client)

        if (byte_array == nil) then
            client:push_packet(protocol.ServerMsg.ContentData, {
                next_state = 1,
                bytes = {}
            })
            fsm.content_request_fsm:clear(client)
            content_loader.stop(client)
            client:kick()
            return
        end

        client:push_packet(protocol.ServerMsg.ContentData, {
            next_state = 0,
            bytes = byte_array
        })
    end
})

fsm.status_fsm:add_state("awaiting_status_request", {
    on_event = function(client, event)
        if event.packet_type == protocol.ClientMsg.StatusRequest then
            return "sending_status"
        end
    end
})

fsm.status_fsm:add_state("sending_status", {
    on_enter = function(client)
        logger.log("The expected packet has been received, sending the status...")
        local icon = nil

        if file.exists(USER_ICON_PATH) then
            icon = file.read_bytes(USER_ICON_PATH)
        else
            icon = file.read_bytes(DEFAULT_ICON_PATH)
        end

        local friends_list = fsm.status_fsm:get_data(client, "friends_list") or {}
        local players = table.keys(sandbox.get_players())
        local friends_states = {}

        for indx, friend in ipairs(friends_list) do
            friends_states[indx] = table.has(players, friend)
        end

        local STATUS = {
            short_desc = CONFIG.server.short_description or '',
            description = CONFIG.server.description or '',
            favicon = icon,
            friends_states = friends_states,
            engine_version = CONFIG.server.version,
            protocol_reference = "Neutron",
            protocol_version = protocol.Version,

            neutron_version = SERVER_VERSION,
            api_version = API_VERSION,

            max = CONFIG.server.max_players,
            online = #players
        }

        client:push_packet(protocol.ServerMsg.StatusResponse, STATUS)
        logger.log("Status has been sent")

        client:kick()
        fsm.status_fsm:clear(client)
        fsm.content_request_fsm:clear(client)
        fsm.general_fsm:transition_to(client, "idle")
    end
})

fsm.joining_fsm:add_state("awaiting_join_game", {
    on_event = function(client, event)
        if event.packet_type == protocol.ClientMsg.JoinGame then
            fsm.joining_fsm:set_data(client, "join_game", event)
            return "sending_packs_list"
        end
    end
})

fsm.joining_fsm:add_state("sending_packs_list", {
    on_enter = function(client)
        local packs = pack.get_installed()
        local plugins = CONFIG.game.plugins

        table.filter(packs, function(_, p)
            if p == "server" or table.has(plugins, p) then
                return false
            end
            return true
        end)

        local DATA = packs

        client:push_packet(protocol.ServerMsg.PacksList, { packs = DATA })
        return "awaiting_packs_hashes"
    end
})

fsm.joining_fsm:add_state("awaiting_packs_hashes", {
    on_event = function(client, event)
        if event.packet_type == protocol.ClientMsg.PackHashes then
            fsm.joining_fsm:set_data(client, "packs_hashes", event.hashes)
            return "joining"
        end
    end
})

fsm.joining_fsm:add_state("joining", {
    on_enter = function(client)
        local function close(call_event)
            fsm.joining_fsm:clear(client)
            fsm.general_fsm:transition_to(client, "idle")
            if call_event then events.emit("server:client_connected", client) end
        end

        local handshake = fsm.joining_fsm:get_data(client, "handshake")
        local packet = fsm.joining_fsm:get_data(client, "join_game")
        local hashes = fsm.joining_fsm:get_data(client, "packs_hashes")

        local hash_status, hash_reason, content_hash_indexes, missing_packs = check_mods(hashes)

        if not hash_status and (not CONFIG.server.dev_mode or CONFIG.server.shallow_dev_mode) then
            logger.log("JoinSuccess has been aborted")
            actions.Disconnect(client, "Inconsistencies in mods:" .. hash_reason, missing_packs)
            close()
            return
        elseif handshake.protocol_version ~= protocol.Version or handshake.protocol_reference ~= "Neutron" then
            logger.log("JoinSuccess has been aborted")
            actions.Disconnect(client, string.format([[
Incorrect protocol version:
    Your version: %s (#%s)
    Server version: %s (#%s)
            ]], handshake.protocol_version, handshake.protocol_reference, protocol.Version, "Neutron"))
            close()
            return
        elseif handshake.engine_version ~= CONFIG.server.version then
            logger.log("JoinSuccess has been aborted")
            actions.Disconnect(client, string.format([[
Incorrect VoxelCore version:
    Your version: %s
    Server version: %s
            ]], handshake.engine_version, CONFIG.server.version))
            close()
            return
        elseif not lib.validate.username(packet.username) then
            logger.log("JoinSuccess has been aborted")
            actions.Disconnect(client, "Incorrect user name")
            close()
            return
        elseif #table.keys(sandbox.get_players()) >= CONFIG.server.max_players then
            logger.log("JoinSuccess has been aborted")
            actions.Disconnect(client, "The server is full")
            close()
            return
        elseif (not table.has(CONFIG.server.whitelist, packet.username) and #CONFIG.server.whitelist > 0) then
            logger.log("JoinSuccess has been aborted")
            actions.Disconnect(client, "You are not on the whitelist")
            close()
            return
        elseif (not table.has(CONFIG.server.whitelist_ip, client.address) and #CONFIG.server.whitelist_ip > 0) then
            logger.log("JoinSuccess has been aborted")
            actions.Disconnect(client, "You are not on the whitelist")
            close()
            return
        elseif table.has(CONFIG.server.blacklist, packet.username) then
            logger.log("JoinSuccess has been aborted")
            actions.Disconnect(client, "You are on the blacklist")
            close()
            return
        elseif sandbox.get_players(true)[packet.username] ~= nil then
            logger.log("JoinSuccess has been aborted")
            actions.Disconnect(client, "A player with that name is already online")
            close()
            return
        elseif sandbox.by_identity.is_online(packet.identity) then
            logger.log("JoinSuccess has been aborted")
            actions.Disconnect(client, "A player with that identity is already online")
            close()
            return
        end

        local account = account_manager.login(packet.identity)
        local account_player = sandbox.join_player(packet.username, account)

        if not account_player then
            logger.log(string.format(
                "For an unknown reason, a player could not be created for [#%s]",
                logger.shorted(packet.identity)
            ), "E")
            return
        end

        client:set_account(account)
        client:set_player(account_player)

        local rules = sandbox.get_all_values(account_player)
        local array_rules = {}

        for rule_name, rule_value in pairs(rules) do
            table.insert(array_rules, { rule_name, rule_value })
        end

        ---

        local state = sandbox.get_player_state(account_player)
        account_player.region_pos = {
            x = math.floor(state.x / 64),
            y = math.floor(state.y / 64),
            z = math.floor(state.z / 64),
        }
        client:set_active(true)

        client:push_packet(protocol.ServerMsg.JoinSuccess, {
            pid = account_player.pid,
            game_time = time.day_time_to_uint16(world.get_day_time()),
            rules = array_rules,
            max_view_distance = math.clamp(CONFIG.server.chunks_loading_distance, 0, 255),
            spawn_chunk = world.get_chunk_data(
                math.floor(state.x / 16),
                math.floor(state.z / 16)
            ),
            player = {
                pos = { x = state.x, y = state.y, z = state.z },
                rot = { x = state.x_rot, y = state.y_rot, z = state.z_rot },
                cheats = { noclip = state.noclip, flight = state.flight },
                infinite_items = state.infinite_items,
                instant_destruction = state.instant_destruction,
                interaction_distance = state.interaction_distance
            },
            content_hash_indexes = json.tostring(content_hash_indexes)
        })
        logger.log("JoinSuccess has been sended")

        ---

        local message = string.format("[#ffff00] [%s] %s", account_player.username, "joined the game")
        chat.echo(message)

        ---

        local data = sandbox.get_inventory(account_player)
        local inv, slot = data.inventory, data.slot

        inventories_manager.init(account_player, player_inventory_controller, content_menu_controller)
        inventories_manager.sync(account_player, 1)

        client:push_packet(protocol.ServerMsg.PlayerHandSlot, { slot = slot })
        perform_task.perform(function()
            events.emit("server:on_player_ready", client)
        end)

        local online_players = {}
        for name, obj in pairs(sandbox.get_players()) do
            online_players[#online_players + 1] = { name, obj.pid }
        end

        client:push_packet(protocol.ServerMsg.OnlinePlayersList, { list = online_players })
        echo.put_event(function(_client)
            _client:push_packet(protocol.ServerMsg.OnlinePlayersListAdd, {
                data = { account_player.username, account_player.pid }
            })
        end, client)
        ---

        if not CONFIG.server.password_auth then
            client.account.is_logged = true
            close(true)
            return
        end

        if account.password == nil then
            chat.tell(
                "Please register using the command /register <password> <confirm password> to secure your account.",
                client)
        elseif not account.is_logged then
            if account.last_session then
                local session = account.last_session;
                local timestamp = os.time(session.timestamp);
                local cur_time = os.time();

                local diff = os.difftime(cur_time, timestamp)
                local session_lifetime = (CONFIG.server.last_session_lifetime or 30) * 60;

                if session.ip == client.address and diff <= session_lifetime then
                    client.account.is_logged = true;
                    chat.tell(string.format("You have logged in via last session. (%s)", os.date(nil, timestamp)), client);
                    return close(true);
                end
            end

            chat.tell("Please log in using the command /login <password> to access your account.", client)
        end

        close(true)
    end
})

fsm.general_fsm:set_default_state("idle")

--- CASES
handlers[protocol.ClientMsg.PlayerCheats] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    sandbox.set_player_state(client.player, {
        noclip = packet.noclip,
        flight = packet.flight
    })
end

handlers[protocol.ClientMsg.PlayerRotation] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    sandbox.set_player_state(client.player, {
        x_rot = packet.x,
        y_rot = packet.y,
        z_rot = packet.z
    })
end


handlers[protocol.ClientMsg.PlayerPosition] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    local x, y, z = packet.pos.x, packet.pos.y, packet.pos.z

    x = x + client.player.region_pos.x * 64
    y = y + client.player.region_pos.y * 64
    z = z + client.player.region_pos.z * 64

    sandbox.set_player_state(client.player, {
        x = x,
        y = y,
        z = z
    })
end


handlers[protocol.ClientMsg.PlayerRegion] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    client.player.region_pos = packet
end

---------

handlers[protocol.ClientMsg.ChatMessage] =
function(packet, client)
    if not client.player then
        return
    end

    local player = sandbox.get_player(client.player)

    local name_in_message = player.username
    if EVENT then
        local colors = EVENT.colors
        local result = ""
        local color_index = 1

        for i = 1, #name_in_message do
            local char = name_in_message:sub(i, i)
            if char ~= " " then
                result = result .. colors[color_index] .. char
                color_index = math.in_range(color_index + 1, { 1, #EVENT.colors })
            else
                result = result .. char
            end
        end

        name_in_message = result .. "[#FFFFFF]"
    end

    local message = string.format("[%s] %s", name_in_message, packet.message)
    local state = chat.command(packet.message, client)
    if state == false then
        if not client.account.is_logged then return end

        chat.echo_with_mentions(message)
    end
end

---------

handlers[protocol.ClientMsg.Disconnect] =
function(packet, client)
    client:kick()
    if not client.account then
        return
    end

    local pid = client.player.pid
    local username = client.player.username

    local message = string.format("[#ffff00] [%s] %s", username, "left the game")
    account_manager.leave(client)

    chat.echo(message)

    local buffer = protocol.create_databuffer()
    buffer:put_packet(protocol.build_packet("server", protocol.ServerMsg.OnlinePlayersListRemove, {
        pid = pid,
    }))

    echo.put_event(
        function(c)
            c.socket:send(buffer.bytes)
        end, client
    )

    chunks_manager.unload_player(client.player)
    inventories_manager.close_inventory(client.player, true)

    events.emit("server:client_disconnected", client)

    if SERVER_OBJECT.host == client then
        console.execute("stop")
    end
end

--------

local function chunk_responce(packet, client, is_timeout)
    local chunk_pos = { x = packet.x, z = packet.z }

    local chunk = sandbox.get_chunk(chunk_pos)

    if not chunk then
        if not is_timeout then
            timeout_executor.push(
                chunk_responce,
                { packet, client, true },
                30
            )
        end

        return
    end

    local DATA = {
        x = packet.x,
        z = packet.z,
        data = chunk
    }

    chunks_manager.load_chunk(client.player, packet.x, packet.z)
    client:push_packet(protocol.ServerMsg.ChunkData, { chunk = DATA })

    return true
end


handlers[protocol.ClientMsg.RequestChunk] = chunk_responce

local function chunks_responce_optimizate(packet, client)
    local chunks_packet = packet.chunks
    local chunks_list = {}

    if not chunks_packet then
        chunks_packet = table.set_default(client.meta, "chunks_queue", {})

        if not chunks_packet then return end
    end

    for indx = 1, #chunks_packet, 2 do
        local x, z = chunks_packet[indx], chunks_packet[indx + 1]

        local chunk = sandbox.get_chunk({ x = x, z = z })
        if chunk then
            table.insert(chunks_list, { x = x, z = z, data = chunk })
            chunks_manager.load_chunk(client.player, x, z)
        else
            local pseudo_packet = {
                x = x,
                z = z,
            }

            chunk_responce(pseudo_packet, client)
        end
    end

    client:push_packet(protocol.ServerMsg.ChunksData, { list = chunks_list })

    return true
end

handlers[protocol.ClientMsg.RequestChunks] = chunks_responce_optimizate

--------

local function infinite_items_check(pid, id)
    local inventory = _G["inventory"]
    if player.is_infinite_items(pid) == false then
        local placed_id = item.index(block.name(id) .. ".item")

        local invid, slot = player.get_inventory(pid)
        local item_id, item_count = inventory.get(invid, slot)

        if item_id ~= placed_id then
            inventory.set(invid, slot, item_id, item_count)
            return
        end

        local remains = item_count - 1

        if remains == 0 then
            item_id = 0
        elseif remains < 0 then
            inventory.set(invid, slot, item_id, item_count)
            return
        end

        inventory.set(invid, slot, item_id, remains)
        return true
    end

    return true
end

local function can_interact_with_block(player_obj, x, y, z, normal_check)
    if true then return true end
    local pid = player_obj.pid
    local camera_offset = player_obj.is_crouching and CROUCHING_CAMERA_OFFSET or STANDING_CAMERA_OFFSET

    local px, py, pz = player.get_pos(pid)
    local hitbox_height = entities.get(player.get_entity(pid)).rigidbody:get_size()[2]
    local dir = player.get_dir(pid)
    local dist = player.get_interaction_distance(pid) + REACH_TOLERANCE

    local hitbox_offset = hitbox_height * (camera_offset / 1.8)

    local raycast = block.raycast({ px, py + hitbox_offset, pz }, dir, dist)

    if not raycast or not raycast.iendpoint then
        return false
    end

    local ix, iy, iz = raycast.iendpoint[1], raycast.iendpoint[2], raycast.iendpoint[3]
    local norm = raycast.normal

    if normal_check then
        local rx = ix + norm[1]
        local ry = iy + norm[2]
        local rz = iz + norm[3]
        return rx == x and ry == y and rz == z
    end

    return ix == x and iy == y and iz == z
end

local function block_is_void(x, y, z)
    local id = block.get(x, y, z)
    return id == 0 or id == -1
end

handlers[protocol.ClientMsg.BlockInteract] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    local x, y, z = packet.pos.x, packet.pos.y, packet.pos.z

    if not can_interact_with_block(client.player, x, y, z, false) then
        return
    end

    local block_id = block.get(x, y, z)
    local block_name = block.name(block_id)
    events.emit(block_name .. ".interact", x, y, z, client.player.pid)
    events.emit("server:block_interact", block_id, x, y, z, client.player.pid)
end

handlers[protocol.ClientMsg.BlockRegionInteract] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    local x, y, z = packet.pos.x, packet.pos.y, packet.pos.z

    x = client.player.region_pos.x * 64 + x
    z = client.player.region_pos.z * 64 + z

    if not can_interact_with_block(client.player, x, y, z, false) then
        return
    end

    local block_id = block.get(x, y, z)
    local block_name = block.name(block_id)
    events.emit(block_name .. ".interact", x, y, z, client.player.pid)
    events.emit("server:block_interact", block_id, x, y, z, client.player.pid)
end

--------

handlers[protocol.ClientMsg.BlockUpdate] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    packet = packet.block
    local x, y, z = packet.pos.x, packet.pos.y, packet.pos.z

    if not can_interact_with_block(client.player, x, y, z, true) then
        return
    end

    if not block.is_replaceable_at(x, y, z) then
        return
    end

    local pid = client.player.pid

    if not infinite_items_check(pid, packet.id) then return end

    sandbox.place_block({
        x = x,
        y = y,
        z = z,
        states = packet.state,
        id = packet.id
    }, pid)
end

handlers[protocol.ClientMsg.BlockRegionUpdate] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    packet = packet.block

    local x, y, z = packet.pos.x, packet.pos.y, packet.pos.z

    x = client.player.region_pos.x * 64 + x
    z = client.player.region_pos.z * 64 + z

    if not can_interact_with_block(client.player, x, y, z, true) then
        return
    end

    if not block.is_replaceable_at(x, y, z) then
        return
    end

    local pid = client.player.pid

    if not infinite_items_check(pid, packet.id) then return end

    sandbox.place_block({
        x = x,
        y = y,
        z = z,
        states = packet.state,
        id = packet.id
    }, pid)
end

--------

handlers[protocol.ClientMsg.BlockDestroy] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    packet = packet.pos

    local x, y, z = packet.x, packet.y, packet.z
    if not can_interact_with_block(client.player, x, y, z, false) then
        return
    end

    if block_is_void(x, y, z) then
        return
    end

    local block_id = block.get(x, y, z)
    local block_name = block.name(block_id)
    local pack = parse_path(block_name)

    events.emit(block_name .. ".breaking", x, y, z, client.player.pid)
    events.emit(pack .. ":.blockbreaking", block_id, x, y, z, client.player.pid)
    sandbox.destroy_block({ x = x, y = y, z = z }, client.player.pid)
end

handlers[protocol.ClientMsg.BlockRegionDestroy] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    packet = packet.pos

    local x, y, z = packet.x, packet.y, packet.z

    x = client.player.region_pos.x * 64 + x
    z = client.player.region_pos.z * 64 + z

    if not can_interact_with_block(client.player, x, y, z, false) then
        return
    end

    if block_is_void(x, y, z) then
        return
    end

    local block_id = block.get(x, y, z)
    local block_name = block.name(block_id)
    local pack = parse_path(block_name)

    events.emit(block_name .. ".breaking", x, y, z, client.player.pid)
    events.emit(pack .. ":.blockbreaking", block_id, x, y, z, client.player.pid)
    sandbox.destroy_block({ x = x, y = y, z = z }, client.player.pid)
end

--------

handlers[protocol.ClientMsg.PackEvent] =
function(packet, client)
    api_events.__emit__(packet.pack, packet.event, packet.bytes, client)
end

handlers[protocol.ClientMsg.PackEnv] =
function(packet, client)
    api_env.__env_update__(packet.pack, packet.env, packet.key, packet.value)
end

handlers[protocol.ClientMsg.KeepAlive] =
function(packet, client)
    local challenge = packet.challenge

    local wait_time = time.uptime() - client.ping.last_upd
    client.ping.ping = wait_time * 1000

    client.ping.waiting = false
end

handlers[protocol.ClientMsg.PlayerHandSlot] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    sandbox.set_selected_slot(client.player, packet.slot)
end

handlers[protocol.ClientMsg.EntitySpawnAttempt] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    local name = entities.def_name(packet.def)
    local conf = entities_manager.get_reg_config(name) or {}

    if conf.spawn_handler then
        conf.spawn_handler(name, packet.args, client)
    end
end

handlers[protocol.ClientMsg.EntityInteract] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    local entity = entities.get(packet.uid)
    if not entity or entity == -1 then return end

    local player_pid = client.player.pid
    local player_eid = client.player.entity_id

    if packet.action == 0 then
        for _, component in pairs(entity.components) do
            (component.on_attacked or function() end)(player_eid, player_pid)
        end
    elseif packet.action == 1 then
        for _, component in pairs(entity.components) do
            (component.on_used or function() end)(player_pid)
        end
    else
        logger.log(string.format(
            'The player "%s" [#%s] attempted to call a non-existent event type on an entity with uid = %s',
            client.player.username, logger.shorted(client.account.identity, packet.uid)), "W")
    end
end

handlers[protocol.ClientMsg.EntityDespawn] =
function(packet, client)
    entities_manager.unload_entity(client.player, packet.uid)
end

handlers[protocol.ClientMsg.KeepAlive] =
function(packet, client)
    local challenge = packet.challenge

    local wait_time = time.uptime() - client.ping.last_upd
    client.ping.ping = wait_time * 1000

    client.ping.waiting = false
end

handlers[protocol.ClientMsg.InventoryClose] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    inventories_manager.close_inventory(client.player, true)
end

handlers[protocol.ClientMsg.InventoryInteract] =
function(packet, client)
    if not client.account or not client.account.is_logged then
        return
    end

    local status = inventories_manager.interact(
        client.player,
        packet.inventory_id,
        packet.slot,
        packet.action,
        packet.mode,
        packet.item_id,
        packet.checksum
    )

    if not status then
        inventories_manager.sync(client.player, packet.inventory_id)
    end
end

handlers[protocol.ClientMsg.ViewDistance] =
function(packet, client)
    client.player.view_distance = packet.distance

    if SERVER_OBJECT.host == client then
        CONFIG.server.chunks_loading_distance = packet.distance

        app.set_setting("chunks.load-distance", packet.distance)

        echo.put_event(function (_client)
            if _client.active ~= true then return end

            _client:push_packet(protocol.ServerMsg.MaxViewDistanceUpdate, { distance = packet.distance })
        end)
    end
end

handlers[protocol.ClientMsg.PlayerCrouching] =
function(packet, client)
    local player = client.player
    player.is_crouching = packet.is_crouching
    if player.entity_id and player.entity_id > 0 then
        local entity = entities.get(player.entity_id)
        entity.rigidbody:set_crouching(packet.is_crouching)
    end
end

return {
    handlers = handlers,
    fsm = fsm
}
