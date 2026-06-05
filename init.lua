local storage = minetest.get_mod_storage()
local stats = minetest.deserialize(storage:get_string("stats")) or {}
local session_starts = {}

-- Cached top 10 lists to prevent real-time sorting lag
local cached_leaderboards = {
    pvp = {},
    playtime = {},
    blocks = {}
}

-- Current active tab tracker per player (default to tab 1: PvP)
local player_active_tab = {}

-- Helper function to ensure zero null values
local function get_player_stats(name)
    if not name or name == "" then return nil end
    if not stats[name] then
        stats[name] = { kills = 0, deaths = 0, playtime = 0, blocks = 0 }
    end
    -- Deep verification against null/nil fields
    stats[name].kills = stats[name].kills or 0
    stats[name].deaths = stats[name].deaths or 0
    stats[name].playtime = stats[name].playtime or 0
    stats[name].blocks = stats[name].blocks or 0
    return stats[name]
end

local function save_data()
    storage:set_string("stats", minetest.serialize(stats))
end

-- Formats seconds into human-readable hours and minutes
local function format_time(seconds)
    local hours = math.floor(seconds / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    return string.format("%dh %dm", hours, minutes)
end

-- Core Leaderboard Processing Logic
local function refresh_leaderboards()
    local now = os.time()
    
    -- Sync current session times for online players before recalculating
    for _, player in ipairs(minetest.get_connected_players()) do
        local name = player:get_player_name()
        if session_starts[name] then
            local p_stats = get_player_stats(name)
            local diff = now - session_starts[name]
            p_stats.playtime = p_stats.playtime + diff
            session_starts[name] = now -- reset baseline to current timestamp
        end
    end
    save_data()

    local pvp_arr, playtime_arr, blocks_arr = {}, {}, {}

    -- Build flat arrays for sorting, ensuring clean data sanitation
    for name, data in pairs(stats) do
        local kills = data.kills or 0
        local deaths = data.deaths or 0
        local kd = deaths == 0 and kills or tonumber(string.format("%.2f", kills / deaths))
        
        table.insert(pvp_arr, {name = name, kills = kills, deaths = deaths, kd = kd})
        table.insert(playtime_arr, {name = name, playtime = data.playtime or 0})
        table.insert(blocks_arr, {name = name, blocks = data.blocks or 0})
    end

    -- Deterministic Sorts (uses tie-breakers to ensure structural stability)
    table.sort(pvp_arr, function(a, b) 
        if a.kd == b.kd then return a.kills > b.kills end
        return a.kd > b.kd 
    end)
    table.sort(playtime_arr, function(a, b) return a.playtime > b.playtime end)
    table.sort(blocks_arr, function(a, b) return a.blocks > b.blocks end)

    -- Wipe and slice out the Top 10 exclusively
    cached_leaderboards.pvp = {}
    cached_leaderboards.playtime = {}
    cached_leaderboards.blocks = {}

    for i = 1, 10 do
        if pvp_arr[i] then table.insert(cached_leaderboards.pvp, pvp_arr[i]) end
        if playtime_arr[i] then table.insert(cached_leaderboards.playtime, playtime_arr[i]) end
        if blocks_arr[i] then table.insert(cached_leaderboards.blocks, blocks_arr[i]) end
    end
end

-- Scheduled 24-Hour Loop (86400 seconds), changed to 1hr
local function daily_refresh_loop()
    refresh_leaderboards()
    minetest.log("action", "[Leaderboards] 1hr have passed by and the leaderboards have bern updated successfully!")
    minetest.after(3595, daily_refresh_loop)
end

-- Initialize Loop and trigger setup cache on start
minetest.after(5, daily_refresh_loop)

-- ==================== EVENT TRACKING ====================

-- Playtime Session Trackers
minetest.register_on_joinplayer(function(player)
    local name = player:get_player_name()
    session_starts[name] = os.time()
    get_player_stats(name) -- Initializes dataset structure immediately
end)

minetest.register_on_leaveplayer(function(player)
    local name = player:get_player_name()
    player_active_tab[name] = nil
    if session_starts[name] then
        local p_stats = get_player_stats(name)
        local total_session = os.time() - session_starts[name]
        p_stats.playtime = p_stats.playtime + total_session
        session_starts[name] = nil
        save_data()
    end
end)

-- Combined Blocks Placed and Dug Tracker
local function increment_block_count(player)
    if not player or not player:is_player() then return end
    local name = player:get_player_name()
    local p_stats = get_player_stats(name)
    if p_stats then
        p_stats.blocks = p_stats.blocks + 1
    end
end

minetest.register_on_placenode(function(pos, newnode, placer)
    increment_block_count(placer)
end)

minetest.register_on_dignode(function(pos, oldnode, digger)
    increment_block_count(digger)
end)

-- PvP Kill/Death Tracker
minetest.register_on_dieplayer(function(player, reason)
    local victim = player:get_player_name()
    local v_stats = get_player_stats(victim)
    if v_stats then
        v_stats.deaths = v_stats.deaths + 1
    end

    if reason.type == "punch" and reason.object and reason.object:is_player() then
        local killer = reason.object:get_player_name()
        if killer and killer ~= victim then
            local k_stats = get_player_stats(killer)
            if k_stats then
                k_stats.kills = k_stats.kills + 1
            end
        end
    end
    save_data()
end)

-- ==================== USER INTERFACE ====================

local function show_leaderboard_formspec(player_name)
    local current_tab = player_active_tab[player_name] or 1
    
    -- Compact, standard responsive size (8 columns wide, 8.5 tall)
    local formspec = "size[8,8.5]" ..
        "background[0,0;8,8.5;gui_formbg.png;true]" ..
        -- Mobile compatible top navigation bar (X, Y, name, choices, active_tab, transparent, draw_border)
        "tabheader[0,0;lb_tabs;PvP Leaderboard,Playtime,Blocks Altered;" .. current_tab .. ";false;true]"

    if current_tab == 1 then
        -- PAGE 1: PvP
        formspec = formspec ..
            "label[0.5,0.6;[ Top 10 PvP Players ]]" ..
            "label[0.5,1.1;#    Player Name                  K/D Rate    (Kills / Deaths)]" ..
            "textlist[0.5,1.5;7,6;pvp_lb;"
        for i, data in ipairs(cached_leaderboards.pvp) do
            formspec = formspec .. string.format("%d.   %s   -   %s   (%d / %d),", i, data.name, tostring(data.kd), data.kills, data.deaths)
        end
        formspec = formspec:gsub(",$", "") .. ";0;true]"

    elseif current_tab == 2 then
        -- PAGE 2: Playtime
        formspec = formspec ..
            "label[0.5,0.6;[ Top 10 Active Playtime ]]" ..
            "label[0.5,1.1;#    Player Name                  Total Time Sessioned]" ..
            "textlist[0.5,1.5;7,6;time_lb;"
        for i, data in ipairs(cached_leaderboards.playtime) do
            formspec = formspec .. string.format("%d.   %s   -   %s,", i, data.name, format_time(data.playtime))
        end
        formspec = formspec:gsub(",$", "") .. ";0;true]"

    elseif current_tab == 3 then
        -- PAGE 3: Blocks
        formspec = formspec ..
            "label[0.5,0.6;[ Top 10 Blocks Altered (Placed + Dug) ]]" ..
            "label[0.5,1.1;#    Player Name                  Total Blocks Modified]" ..
            "textlist[0.5,1.5;7,6;blocks_lb;"
        for i, data in ipairs(cached_leaderboards.blocks) do
            formspec = formspec .. string.format("%d.   %s   -   %d,", i, data.name, data.blocks)
        end
        formspec = formspec:gsub(",$", "") .. ";0;true]"
    end

    formspec = formspec .. "button_exit[3.0,7.7;2,0.5;close;Close]"
    minetest.show_formspec(player_name, "simple_leaderboards:board", formspec)
end

-- Formspec Event Handler to process tab switches
minetest.register_on_player_receive_fields(function(player, formname, fields)
    if formname ~= "simple_leaderboards:board" then return false end
    
    if fields.lb_tabs then
        local tab_index = tonumber(fields.lb_tabs)
        local name = player:get_player_name()
        player_active_tab[name] = tab_index
        show_leaderboard_formspec(name) -- Redraw menu seamlessly with the chosen page
        return true
    end
end)

-- Chat command for players to access the menu
minetest.register_chatcommand("leaderboard", {
    aliases = {"lb", "top"},
    description = "Displays the server leaderboards category menu.",
    privs = {},
    func = function(name)
        player_active_tab[name] = 1 -- Default to page 1 on fresh command open
        show_leaderboard_formspec(name)
        return true
    end,
})
