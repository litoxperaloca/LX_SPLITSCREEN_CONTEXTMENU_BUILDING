--[[
    LX_SPLITSCREEN_CONTEXTMENU_BUILDING
    "Quick build" in the world context menu (right click / controller button), the way B41
    did it: walls, frames, doors, floors, fences and stairs in wood, metal and brick/stone,
    plus furniture and outdoors, WITHOUT opening B42's build window (which is very wide and
    in split-screen falls outside the player's viewport).

    It uses exactly the same system as the vanilla window:
      BuildLogic (Java)  -> buildable recipes, validity (skill / recipe known)
                            and availability (materials and tools)
      ISBuildIsoEntity   -> placement cursor (mouse or controller: d-pad moves, LB/RB rotate,
                            A builds, B cancels), consumes materials and starts the action.
    After each build the cursor stays active so you can keep building (like B41).

    NOTHING IS WORKED OUT UNTIL YOU LOOK AT IT. The game asks for this menu on every right
    click, and asking BuildLogic about every recipe is the expensive part. Opening the context
    menu only adds one line; each submenu is filled when its option is first highlighted, and
    each tooltip is written when its recipe is.
]]

LXContextBuild = LXContextBuild or {}
local M = LXContextBuild

-- Main categories, in menu order. 'key' is BuildLogic's own category name. Any other category,
-- the game's or a mod's, goes under "More".
M.CATEGORIES = {
    { key = "Carpentry", text = "UI_LXCB_cat_carpentry" },
    { key = "Welding", text = "UI_LXCB_cat_welding" },
    { key = "Masonry", text = "UI_LXCB_cat_masonry" },
    { key = "Furniture", text = "UI_LXCB_cat_furniture" },
    { key = "Outdoors", text = "UI_LXCB_cat_outdoors" },
}
-- Not things you place with a build cursor: they act on an existing wall or window.
M.EXCLUDED = { ["Debug"] = true, ["Wall Coverings"] = true, ["Barricades"] = true }

-- Grouped by the recipe's internal name (order matters: first match wins).
M.GROUPS = {
    { key = "stairs", text = "UI_LXCB_grp_stairs", match = { "stairs" } },
    { key = "doorframe", text = "UI_LXCB_grp_doorframes", match = { "doorframe" } },
    { key = "windowframe", text = "UI_LXCB_grp_windowframes", match = { "windowframe" } },
    { key = "wall", text = "UI_LXCB_grp_walls", match = { "wall" } },
    { key = "door", text = "UI_LXCB_grp_doors", match = { "door", "gate" } },
    { key = "floor", text = "UI_LXCB_grp_floors", match = { "floor" } },
    { key = "fence", text = "UI_LXCB_grp_fences", match = { "fence" } },
    { key = "table", text = "UI_LXCB_grp_tables", match = { "table" } },
    { key = "seating", text = "UI_LXCB_grp_seating", match = { "chair", "stool", "bench" } },
    { key = "shelves", text = "UI_LXCB_grp_shelves", match = { "shelves", "bookcase" } },
    { key = "storage", text = "UI_LXCB_grp_storage", match = { "crate", "locker", "cabinet" } },
    { key = "counters", text = "UI_LXCB_grp_counters", match = { "barelement", "counter" } },
    { key = "shelter", text = "UI_LXCB_grp_shelters", match = { "shelter" } },
    { key = "water", text = "UI_LXCB_grp_water", match = { "raincollector" } },
}
M.OTHERS = { key = "others", text = "UI_LXCB_grp_others" }
M.MAX_FLAT = 9   -- categories with few recipes are listed without subgroups
M.MAX_RECENT = 8 -- pieces remembered per character

-- What to list: everything, only what the character knows how to build, or only what can be built now.
local SHOW_ALL, SHOW_KNOWN, SHOW_READY = 1, 2, 3
local opt = { enabled = true, counts = true, show = SHOW_ALL }

local function log(msg) print("[LX_ContextBuild] " .. tostring(msg)) end

-- ---------------------------------------------------------------- catalogue (once)
-- { byName = { [recipe name] = entry }, main = { category, ... }, more = { category, ... } }
-- entry = { recipe, name, display, group }     category = { title, entries }
local catalog = nil

local function groupKeyFor(name)
    local low = string.lower(name or "")
    for _, g in ipairs(M.GROUPS) do
        for _, k in ipairs(g.match) do
            if string.find(low, k, 1, true) then return g.key end
        end
    end
    return M.OTHERS.key
end

-- The name the game's own build window shows. A mod that did not translate its category gets it as written.
local function categoryTitle(key)
    local id = "IGUI_CraftingCategories_" .. string.upper(string.sub(key, 1, 1)) .. string.sub(key, 2)
    local text = getText(id)
    return text ~= id and text or key
end

local function buildCatalog(player)
    local logic = BuildLogic.new(player, nil, nil)
    local all = logic:getAllBuildableRecipes()
    local lists, result = {}, { byName = {}, main = {}, more = {} }
    for i = 0, all:size() - 1 do
        local recipe = all:get(i)
        local key = recipe:getCategory() or "Miscellaneous"
        local placeable = false
        if not M.EXCLUDED[key] then
            -- drop recipes with no placeable object (e.g. vanilla's Wooden_Windows is broken)
            local ok, obj = pcall(function()
                logic:setRecipe(recipe)
                return logic:getSelectedBuildObject()
            end)
            placeable = ok and obj ~= nil
            if not placeable then log("recipe skipped (no placeable object): " .. tostring(recipe:getName())) end
        end
        if placeable then
            local name = recipe:getName()
            local display = recipe:getTranslationName()
            if not display or display == "" then display = name end
            local entry = { recipe = recipe, name = name, display = display, group = groupKeyFor(name) }
            lists[key] = lists[key] or {}
            table.insert(lists[key], entry)
            result.byName[name] = entry
        end
    end
    for _, list in pairs(lists) do
        table.sort(list, function(a, b) return a.display < b.display end)
    end
    for _, c in ipairs(M.CATEGORIES) do
        if lists[c.key] then
            table.insert(result.main, { title = getText(c.text), entries = lists[c.key] })
            lists[c.key] = nil
        end
    end
    for key, list in pairs(lists) do
        table.insert(result.more, { title = categoryTitle(key), entries = list })
    end
    table.sort(result.more, function(a, b) return a.title < b.title end)
    return result
end

-- ---------------------------------------------------------------- available inventory
-- Counts items (and drainable uses) across every reachable container, for the first tooltip shown.
local function countItems(containers)
    local counts, uses = {}, {}
    for c = 0, containers:size() - 1 do
        local items = containers:get(c):getItems()
        for i = 0, items:size() - 1 do
            local it = items:get(i)
            local t = it:getFullType()
            counts[t] = (counts[t] or 0) + 1
            if it.getCurrentUses then
                local ok, u = pcall(it.getCurrentUses, it)
                if ok and u then uses[t] = (uses[t] or 0) + u end
            end
        end
    end
    return counts, uses
end

local function perkName(perk)
    local ok, n = pcall(perk.getName, perk)
    if ok and n then return n end
    return tostring(perk)
end

-- ---------------------------------------------------------------- tooltip
-- Fills the menu's tooltip for one recipe. Runs when the option is highlighted: writing all of
-- them up front meant building every recipe's text each time the menu opened, seen or not.
local function fillTooltip(tip, player, entry, info, counts, uses)
    local recipe = entry.recipe
    tip:setName(entry.display)
    local d = ""

    -- requirements (skill / recipe known)
    local n = recipe:getRequiredSkillCount()
    for i = 0, n - 1 do
        local rs = recipe:getRequiredSkill(i)
        local have = player:getPerkLevel(rs:getPerk())
        local ok = have >= rs:getLevel()
        d = d .. (ok and " <RGB:0.6,1,0.6> " or " <RGB:1,0.4,0.4> ") .. perkName(rs:getPerk()) .. " " .. rs:getLevel()
            .. " (" .. getText("UI_LXCB_you_have") .. " " .. have .. ") <LINE>"
    end
    if recipe:needToBeLearn() and not player:isRecipeKnown(recipe) then
        d = d .. " <RGB:1,0.4,0.4> " .. getText("UI_LXCB_not_learned") .. " <LINE>"
    end

    -- materials and tools
    local inputs = recipe:getInputs()
    if inputs and inputs:size() > 0 then
        d = d .. " <RGB:1,1,1> " .. getText("UI_LXCB_needs") .. " <LINE>"
        for i = 0, inputs:size() - 1 do
            local input = inputs:get(i)
            local possible = input:getPossibleInputItems()
            if possible and possible:size() > 0 then
                local byUses = not input:isItemCount()
                local required = byUses and input:getAmount() or input:getIntAmount()
                local available = 0
                for m = 0, possible:size() - 1 do
                    local ft = possible:get(m):getFullName()
                    available = available + (byUses and (uses[ft] or 0) or (counts[ft] or 0))
                end
                local nameTxt = getItemNameFromFullType(possible:get(0):getFullName())
                if possible:size() > 1 then nameTxt = nameTxt .. " " .. getText("UI_LXCB_or_similar") end
                local isTool = input:isKeep() or input:isTool()
                local color = (available >= required) and " <RGB:0.6,1,0.6> " or " <RGB:1,0.4,0.4> "
                if isTool then
                    d = d .. color .. getText("UI_LXCB_tool") .. " " .. nameTxt .. " <LINE>"
                else
                    d = d .. color .. nameTxt .. " " .. math.min(available, required) .. "/" .. required .. " <LINE>"
                end
            end
        end
    end

    if info and info:isValid() and not info:isCanPerform() then
        d = d .. " <RGB:1,0.8,0.3> " .. getText("UI_LXCB_missing") .. " <LINE>"
    end
    tip.description = d
    local ok, tex = pcall(recipe.getIconTexture, recipe)
    tip.texture = ok and tex or nil
end

-- ---------------------------------------------------------------- build (cursor)
local function getTool(inputScript, inventory)
    if not inputScript then return nil end
    local entryItems = inputScript:getPossibleInputItems()
    for m = 0, entryItems:size() - 1 do
        local itemType = entryItems:get(m):getFullName()
        local result = inventory:getAllTypeEvalRecurse(itemType, ISBuildIsoEntity.predicateMaterial)
        if result:size() > 0 then return result:get(0):getFullType() end
    end
    return nil
end

function M.onStopCraft(ctx)
    -- a build finished (or was cancelled): re-arm the cursor for the next one
    local ok, err = pcall(function()
        local n = ctx.player:getPlayerNum()
        if getCell():getDrag(n) ~= ctx.cursor then return end
        ctx.logic:setContainers(ISInventoryPaneContextMenu.getContainers(ctx.player))
        ctx.logic:autoPopulateInputs()
        local can = ctx.logic:canPerformCurrentRecipe() or ctx.player:isBuildCheat()
        ctx.cursor.blockBuild = not can
    end)
    if not ok then log("onStopCraft: " .. tostring(err)) end
end

-- Most recent first, kept with the character.
local function remember(player, name)
    local data = player:getModData()
    local recent = { name }
    for _, other in ipairs(data.LXCB_recent or {}) do
        if other ~= name and #recent < M.MAX_RECENT then table.insert(recent, other) end
    end
    data.LXCB_recent = recent
end

function M.onBuild(player, entry, logic)
    remember(player, entry.name)
    local ok, err = pcall(function()
        local n = player:getPlayerNum()
        local containers = ISInventoryPaneContextMenu.getContainers(player)
        logic:setContainers(containers)
        logic:setRecipe(entry.recipe)
        logic:autoPopulateInputs()
        local info = logic:getSelectedBuildObject()
        if not info then
            log("recipe " .. tostring(entry.name) .. " has no placeable object")
            return
        end
        local cursor = ISBuildIsoEntity:new(player, info, 1, containers, logic)
        cursor.dragNilAfterPlace = false -- stays active to build another piece
        cursor.blockAfterPlace = true    -- blocked while the action runs
        local inventory = player:getInventory()
        cursor.equipBothHandItem = getTool(entry.recipe:getToolBoth(), inventory)
        cursor.firstItem = getTool(entry.recipe:getToolRight(), inventory)
        cursor.secondItem = getTool(entry.recipe:getToolLeft(), inventory)
        cursor.blockBuild = not (logic:canPerformCurrentRecipe() or player:isBuildCheat())
        logic:addEventListener("onStopCraft", M.onStopCraft, { player = player, cursor = cursor, logic = logic })
        getCell():setDrag(cursor, n)
    end)
    if not ok then log("onBuild: " .. tostring(err)) end
end

-- ---------------------------------------------------------------- menu
-- session: what one opened menu shares, worked out as it is needed
--   { player, logic, containers, counts, uses }

local function infoOf(session, entry)
    return session.logic:getCachedRecipeInfo(entry.recipe)
end

local function isShown(session, entry)
    if opt.show == SHOW_ALL then return true end
    local info = infoOf(session, entry)
    if opt.show == SHOW_KNOWN then return info:isValid() end
    return info:isAvailable()
end

local function shownOf(session, entries)
    if opt.show == SHOW_ALL then return entries end
    local list = {}
    for _, e in ipairs(entries) do
        if isShown(session, e) then table.insert(list, e) end
    end
    return list
end

local function label(session, text, entries)
    if not opt.counts then return text end
    local n = 0
    for _, e in ipairs(entries) do
        if infoOf(session, e):isAvailable() then n = n + 1 end
    end
    return text .. " (" .. n .. "/" .. #entries .. ")"
end

-- A submenu whose options are added the first time it is about to be seen.
local function addLazyMenu(menu, text, fill)
    local option = menu:addOption(text, nil, nil)
    local sub = ISContextMenu:getNew(menu)
    menu:addSubMenu(option, sub)
    option.lxcbFill = function()
        option.lxcbFill = nil
        local ok, err = pcall(fill, sub)
        if not ok then log("error filling the menu: " .. tostring(err)) end
    end
    option.onHighlightParams = {}
    option.onHighlight = function(o, _, highlighted)
        if highlighted and o.lxcbFill then o.lxcbFill() end
    end
    return option
end

-- The highlight is noticed when the menu is drawn. If the button is pressed before that, fill it first.
if ISContextMenu and not ISContextMenu.lxcbWrapped then
    ISContextMenu.lxcbWrapped = true
    for _, name in ipairs({ "onMouseUp", "onJoypadDown", "onJoypadDirRight" }) do
        local original = ISContextMenu[name]
        ISContextMenu[name] = function(self, ...)
            local option = self.options[self.mouseOver]
            if option and option.lxcbFill then option.lxcbFill() end
            return original(self, ...)
        end
    end
end

local function addEntry(session, menu, tip, entry, text)
    local info = infoOf(session, entry)
    local option = menu:addOption(text or entry.display, session.player, M.onBuild, entry, session.logic)
    if not info:isAvailable() then option.notAvailable = true end
    option.toolTip = tip
    option.onHighlightParams = {}
    option.onHighlight = function(_, _, highlighted)
        if not highlighted then return end
        local ok, err = pcall(function()
            if not session.counts then session.counts, session.uses = countItems(session.containers) end
            fillTooltip(tip, session.player, entry, info, session.counts, session.uses)
        end)
        if not ok then log("tooltip: " .. tostring(err)) end
    end
end

local function addEntries(session, menu, entries)
    local tip = ISWorldObjectContextMenu.addToolTip()
    for _, e in ipairs(entries) do addEntry(session, menu, tip, e) end
end

local function fillCategory(session, menu, entries)
    -- subgroups in M.GROUPS order, "Others" last
    local byGroup, order = {}, {}
    for _, e in ipairs(entries) do
        byGroup[e.group] = byGroup[e.group] or {}
        table.insert(byGroup[e.group], e)
    end
    for _, g in ipairs(M.GROUPS) do
        if byGroup[g.key] then table.insert(order, g) end
    end
    if byGroup[M.OTHERS.key] then table.insert(order, M.OTHERS) end
    if #entries <= M.MAX_FLAT or #order == 1 then return addEntries(session, menu, entries) end
    for _, g in ipairs(order) do
        local list = byGroup[g.key]
        addLazyMenu(menu, label(session, getText(g.text), list), function(sub) addEntries(session, sub, list) end)
    end
end

local function addCategories(session, menu, categories)
    for _, c in ipairs(categories) do
        local entries = shownOf(session, c.entries)
        if #entries > 0 then
            addLazyMenu(menu, label(session, c.title, entries), function(sub) fillCategory(session, sub, entries) end)
        end
    end
end

local function fillRoot(player, menu)
    if not catalog then catalog = buildCatalog(player) end
    local session = { player = player, logic = BuildLogic.new(player, nil, nil),
        containers = ISInventoryPaneContextMenu.getContainers(player) }
    session.logic:getAllBuildableRecipes() -- registers the recipes for getSelectedBuildObject()
    session.logic:setContainers(session.containers)

    -- the last piece one press away, the ones before it in a submenu
    local recent = {}
    for _, name in ipairs(player:getModData().LXCB_recent or {}) do
        local entry = catalog.byName[name]
        if entry and isShown(session, entry) then table.insert(recent, entry) end
    end
    if recent[1] then
        addEntry(session, menu, ISWorldObjectContextMenu.addToolTip(), recent[1], getText("UI_LXCB_repeat", recent[1].display))
        table.remove(recent, 1)
    end
    if recent[1] then
        addLazyMenu(menu, getText("UI_LXCB_recent"), function(sub) addEntries(session, sub, recent) end)
    end

    addCategories(session, menu, catalog.main)
    local more = {}
    for _, c in ipairs(catalog.more) do
        if #shownOf(session, c.entries) > 0 then table.insert(more, c) end
    end
    if #more > 0 then
        addLazyMenu(menu, getText("UI_LXCB_more"), function(sub) addCategories(session, sub, more) end)
    end
    if menu:isEmpty() then
        menu:addOption(getText("UI_LXCB_nothing"), nil, nil).notAvailable = true
    end
end

local function onFillWorldObjectContextMenu(playerNum, context, worldobjects, test)
    if not opt.enabled then return end
    local player = getSpecificPlayer(playerNum)
    if not player or player:isDead() or player:getVehicle() then return end
    if test then return ISWorldObjectContextMenu.setTest() end
    addLazyMenu(context, getText("UI_LXCB_root"), function(sub) fillRoot(player, sub) end)
end

Events.OnFillWorldObjectContextMenu.Add(onFillWorldObjectContextMenu)

-- ---------------------------------------------------------------- options
if PZAPI and PZAPI.ModOptions then
    local o = PZAPI.ModOptions:create("LXContextBuild", getText("UI_LXCB_name"))
    o:addDescription(getText("UI_LXCB_desc"))
    o:addSeparator()
    local tEnabled = o:addTickBox("ENABLED", getText("UI_LXCB_enable"), true, getText("UI_LXCB_enable_tip"))
    local tCounts = o:addTickBox("COUNTS", getText("UI_LXCB_counts"), true, getText("UI_LXCB_counts_tip"))

    local cShow = o:addComboBox("SHOW", getText("UI_LXCB_show"), getText("UI_LXCB_show_tip"))
    cShow:addItem(getText("UI_LXCB_show_all"), true)
    cShow:addItem(getText("UI_LXCB_show_known"), false)
    cShow:addItem(getText("UI_LXCB_show_ready"), false)

    -- Greys the other settings out while the menu is off.
    local function setRestEnabled(on)
        tCounts:setEnabled(on == true)
        cShow:setEnabled(on == true)
    end

    o.apply = function()
        opt.enabled = tEnabled:getValue() == true
        opt.counts = tCounts:getValue() == true
        opt.show = cShow:getValue()
        setRestEnabled(opt.enabled)
    end

    -- onChange runs on the click, BEFORE the options screen writes the new value into the
    -- option (MainOptions does that in its own apply()), so getValue() would still hand back
    -- the previous one here. Use the value we are given, and only touch the greying: the real
    -- settings are read in apply(), which PZAPI calls right after committing every value.
    tEnabled.onChange = function(_, value) setRestEnabled(value) end

    -- PZAPI does not call apply() on load: force it on menu entry and on game start.
    Events.OnMainMenuEnter.Add(function() o:apply() end)
    Events.OnGameStart.Add(function() o:apply() end)
end
