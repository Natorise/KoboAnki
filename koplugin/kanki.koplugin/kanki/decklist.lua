--[[--
Deck list: a full-screen KOReader Menu (so paging, page keys and swipes behave like the rest of
KOReader) with a custom header:

  [≡]                    Anki                        [X]
  Last sync: 5 min ago · me@example.com          [ Sync ]
  ----------------------------------------------------------
  Medicine                                  3 · 1 · 12
    ▾ Paper B                               0 · 2 · 5
        Cardiology                          0 · 0 · 3

Rows are indented by depth; the right column is "new · learn · due". Tap a deck to study it,
long-press a parent deck to collapse/expand it (local to this device, for this session).
Decks with nothing due are greyed.

All behaviour (open deck, sync, close) is delegated to `app` (kanki/app.lua).
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local ButtonDialog = require("ui/widget/buttondialog")
local Client = require("kanki/client")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local Menu = require("ui/widget/menu")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UI = require("kanki/uihelpers")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")
local Screen = Device.screen

---------------------------------------------------------------------------------------------------
-- Header used as Menu's custom_title_bar. Implements the bits of TitleBar's interface Menu uses:
-- getHeight(), getSize(), paintTo(), generateVerticalLayout(), setTitle(), setSubTitle().

local DeckHeader = WidgetContainer:extend{
    width = nil,
    show_parent = nil,
    on_menu = nil,
    on_close = nil,
    on_sync = nil,
}

function DeckHeader:init()
    self.title_bar = TitleBar:new{
        width = self.width,
        fullscreen = true,
        align = "center",
        title = _("Anki"),
        subtitle = "",
        left_icon = "appbar.menu",
        left_icon_tap_callback = function()
            if self.on_menu then self.on_menu() end
        end,
        close_callback = function()
            if self.on_close then self.on_close() end
        end,
        show_parent = self.show_parent,
    }
    local pad = Size.padding.large
    self.sync_button = Button:new{
        text = _("Sync"),
        width = Screen:scaleBySize(120),
        text_font_size = 20,
        bordersize = Size.border.button,
        radius = Size.radius.button,
        callback = function()
            if self.on_sync then self.on_sync() end
        end,
        show_parent = self.show_parent,
    }
    local button_size = self.sync_button:getSize()
    local status_w = self.width - button_size.w - 3 * pad
    self._status_text = " "
    self.status_widget = TextWidget:new{
        text = self._status_text,
        face = Font:getFace("x_smallinfofont", 17),
        max_width = status_w,
    }
    local status_row = HorizontalGroup:new{
        align = "center",
        HorizontalSpan:new{ width = pad },
        LeftContainer:new{
            dimen = Geom:new{ w = status_w, h = button_size.h },
            self.status_widget,
        },
        HorizontalSpan:new{ width = pad },
        self.sync_button,
        HorizontalSpan:new{ width = pad },
    }
    -- TitleBar's corner icons have extended tap zones (padding_bottom = icon size) that overflow
    -- below TitleBar:getHeight(). Without this spacer, a tap on the top edge of our Sync button
    -- (under the X) would hit Close, i.e. exit KOReader when autostarted.
    local overflow = 0
    for _, b in ipairs({ self.title_bar.left_button, self.title_bar.right_button }) do
        if b then
            overflow = math.max(overflow, b:getSize().h - self.title_bar:getHeight())
        end
    end
    local group = VerticalGroup:new{
        align = "left",
        self.title_bar,
        VerticalSpan:new{ width = overflow },
        status_row,
        VerticalSpan:new{ width = Size.padding.default },
        LineWidget:new{ dimen = Geom:new{ w = self.width, h = Size.line.thick } },
    }
    self[1] = group
    local size = group:getSize()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = size.h }
end

function DeckHeader:getSize()
    return Geom:new{ w = self.dimen.w, h = self.dimen.h }
end

function DeckHeader:getHeight()
    return self.dimen.h
end

function DeckHeader:paintTo(bb, x, y)
    self.dimen.x = x
    self.dimen.y = y
    self[1]:paintTo(bb, x, y)
end

function DeckHeader:generateVerticalLayout()
    return {}
end

function DeckHeader:generateHorizontalLayout()
    return {}
end

function DeckHeader:setTitle() end
function DeckHeader:setSubTitle() end
function DeckHeader:setLeftIcon() end

function DeckHeader:setStatus(text)
    if not text or text == "" then
        text = " "
    end
    if text == self._status_text then return end
    self._status_text = text
    self.status_widget:setText(text)
    UIManager:setDirty(self.show_parent, "ui", self.dimen)
end

--- Subtitle under the title, e.g. "67 cards due" (AnkiDroid-style).
function DeckHeader:setDue(text)
    text = text or ""
    if self._due == text then return end
    self._due = text
    self.title_bar:setSubTitle(text)
    if self.show_parent then
        UIManager:setDirty(self.show_parent, "ui", self.dimen)
    end
end

---------------------------------------------------------------------------------------------------

local DeckList = Menu:extend{
    name = "kanki_decklist",
    covers_fullscreen = true,
    is_borderless = true,
    is_popout = false,
    single_line = true,
    app = nil, -- kanki/app.lua
}

function DeckList:init()
    self.width = Screen:getWidth()
    self.screen_h = Screen:getHeight()
    -- Bottom strip for the AnkiDroid-style "Studied … today" line, outside the scrolling list.
    self.studied_h = Screen:scaleBySize(34)
    self.height = self.screen_h - self.studied_h
    self.collapsed_override = {}
    self.decks = nil
    self.header = DeckHeader:new{
        width = self.width,
        show_parent = self,
        on_menu = function() self.app:showDeckListMenu() end,
        on_close = function() self:onKankiUserClose() end,
        on_sync = function() self.app:syncNow() end,
    }
    self.custom_title_bar = self.header
    self.item_table = self:_placeholderItems(_("Starting Anki…"))
    Menu.init(self)
    -- Repaints must cover the strip below the list.
    self.dimen.h = self.screen_h
    self.studied_text_widget = TextWidget:new{
        text = "",
        face = Font:getFace("x_smallinfofont", 15),
        max_width = self.width - 2 * Size.padding.large,
    }
    self.studied_frame = FrameContainer:new{
        width = self.width,
        height = self.studied_h,
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
        margin = 0,
        CenterContainer:new{
            dimen = Geom:new{ w = self.width, h = self.studied_h },
            self.studied_text_widget,
        },
    }
    -- Menu binds the Back key to "Close". But "Close" is also *broadcast* by KOReader at power off,
    -- reboot and USB mass storage, where we must just get out of the way (not run the
    -- exit-to-Kobo logic). So the user's Back key gets its own event name.
    if self.key_events.Close then
        self.key_events.KankiUserClose = self.key_events.Close
        self.key_events.Close = nil
    end
end

--- Menu prints "Page 1 of 1" even for a single page; the deck list is short and has its own bottom
--- strip, so blank that line unless there really is more than one page.
function DeckList:updatePageInfo(select_number)
    Menu.updatePageInfo(self, select_number)
    if self.page_info_text and (self.page_num or 1) == 1 then
        self.page_info_text:setText("")
    end
end

function DeckList:setStatus(text)
    self.header:setStatus(text)
end

function DeckList:setDue(text)
    self.header:setDue(text)
end

--- Bottom strip: "Studied 132 cards in 30 min today" (AnkiDroid-style), or nil to clear it.
function DeckList:setStudied(text)
    if self.studied_text == text then return end
    self.studied_text = text
    if self.studied_text_widget then
        self.studied_text_widget:setText(text or "")
    end
    UIManager:setDirty(self, "ui")
end

--- Above the list, below the header: paint the strip after the menu itself.
function DeckList:paintTo(bb, x, y)
    WidgetContainer.paintTo(self, bb, x, y)
    if self.studied_frame then
        self.studied_frame:paintTo(bb, x, y + self.height)
    end
end

function DeckList:_placeholderItems(text, callback)
    return {
        {
            text = text,
            dim = callback == nil,
            select_enabled = callback ~= nil,
            callback = callback,
        },
    }
end

--- Replace the list with a single message row (optionally tappable).
function DeckList:showPlaceholder(text, callback)
    self.decks = nil
    self:switchItemTable(nil, self:_placeholderItems(text, callback))
end

function DeckList:_isCollapsed(deck)
    local override = self.collapsed_override[deck.id]
    if override ~= nil then
        return override
    end
    return deck.collapsed and true or false
end

local INDENT = "\u{2003}" -- em space
local function countsText(deck)
    return string.format("%d · %d · %d", tonumber(deck.new) or 0, tonumber(deck.learning) or 0,
        tonumber(deck.review) or 0)
end

function DeckList:_deckItem(deck, collapsed)
    local depth = tonumber(deck.depth) or 0
    local marker = ""
    if deck.has_children then
        marker = collapsed and "▸ " or "▾ "
    end
    local due = (tonumber(deck.new) or 0) + (tonumber(deck.learning) or 0) + (tonumber(deck.review) or 0)
    return {
        text = string.rep(INDENT, depth) .. marker .. (deck.short_name or deck.name or "?"),
        mandatory = countsText(deck),
        bold = deck.id == self.current_id,
        dim = due == 0,
        deck = deck,
        callback = function()
            self.app:openDeck(deck)
        end,
    }
end

function DeckList:_rebuild(keep_page)
    local items = {}
    local hide_below
    for _, deck in ipairs(self.decks or {}) do
        local depth = tonumber(deck.depth) or 0
        if hide_below and depth > hide_below then -- luacheck: ignore 542
            -- inside a collapsed parent
        else
            hide_below = nil
            local collapsed = self:_isCollapsed(deck)
            if deck.has_children and collapsed then
                hide_below = depth
            end
            table.insert(items, self:_deckItem(deck, collapsed))
        end
    end
    if #items == 0 then
        items = self:_placeholderItems(_("No decks."))
    end
    self:switchItemTable(nil, items, keep_page and -1 or nil)
end

--- Show a GET /decks body.
function DeckList:setDecks(body, keep_page)
    self.decks = body.decks or {}
    self.current_id = body.current_id
    self:_rebuild(keep_page)
end

-- Long-press: parent decks collapse/expand (as before); a leaf deck opens Anki's deck menu.
function DeckList:onMenuHold(item)
    local deck = item and item.deck
    if not deck then return true end
    if deck.has_children then
        self.collapsed_override[deck.id] = not self:_isCollapsed(deck)
        self:_rebuild(true)
        return true
    end
    local dialog
    local function open_now()
        UIManager:close(dialog)
        self.app:openDeck(deck)
    end
    local function bump(new_cards, review_cards)
        UIManager:close(dialog)
        local res, err = Client:selectDeck(deck.id)
        if res then
            res, err = Client:studyMore(new_cards, review_cards)
        end
        if not res then
            UI.showError(err)
            return
        end
        self.app:openDeck(deck)
    end
    dialog = ButtonDialog:new{
        title = deck.short_name or deck.name,
        buttons = {
            { { text = _("Study"), callback = open_now } },
            {
                { text = _("+10 new"), callback = function() bump(10, 0) end },
                { text = _("+20 new"), callback = function() bump(20, 0) end },
            },
            {
                { text = _("+10 reviews"), callback = function() bump(0, 10) end },
                { text = _("+20 reviews"), callback = function() bump(0, 20) end },
            },
            { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
        },
    }
    UIManager:show(dialog)
    return true
end

-- Title bar X / Back key: let the app decide (close, or exit to Kobo when autostarted).
function DeckList:onKankiUserClose()
    self.app:onDeckListClose()
    return true
end

function DeckList:closeWidget()
    if self.app and self.app.decklist == self then
        self.app.decklist = nil
    end
    UIManager:close(self, "flashui")
end

-- KOReader is quitting (Exit), powering off / rebooting / entering USB mass storage (Close):
-- just get off the window stack so UIManager can exit. Don't return true: these are broadcasts.
function DeckList:onExit()
    if self.app and self.app.decklist == self then
        self.app.decklist = nil
    end
    UIManager:close(self)
end
DeckList.onClose = DeckList.onExit

return DeckList
