-- References: floating windows with reference images, pasted from the
-- clipboard or loaded from files. They belong to a sprite: the windows follow
-- the active sprite and are kept next to it, in a <title>.references file.

local Store  -- reference files (store.lua), loaded in init()
local prefs  -- plugin.preferences, kept between sessions

local FILE_TYPES = { "png", "jpg", "jpeg", "webp", "gif", "bmp", "tga", "pcx", "qoi",
                     "aseprite", "ase" }
local WINDOW_SIDE = 320   -- longest side of the view when a window gets its image
local EMPTY_W, EMPTY_H = 320, 240  -- size of the view in a window with no image
local MIN_VIEW = 96       -- the view can't be made smaller than this
local MAX_SIDE = 2048     -- bigger images are downscaled when they're added
local MAX_ZOOM = 32
local WHEEL_FACTOR = 1.2  -- zoom per wheel step
local CASCADE = 16        -- offset of each new window from the previous one
local SYNC_DELAY = 0.05
local SAVE_DELAY = 0.5

local SURROUND = Color{ r=72, g=72, b=72 }
local CELL = 8  -- checkerboard cell size
local CHECKER_A = app.pixelColor.rgba(120, 120, 120)
local CHECKER_B = app.pixelColor.rgba(150, 150, 150)

-- Small buttons drawn over the top-right corner of the view, like the ones
-- in a window's title bar
local BUTTONS = {
  { key="pick", tip="Eyedropper: left click FG, right click BG (or hold Alt)" },
  { key="fit", tip="Fit: show the whole image" },
}
local BUTTON_W, BUTTON_H = 9, 11  -- size of the theme's window buttons
local BUTTON_MARGIN = 3
local ICONS = {  -- 5x6, drawn with the theme's button text color
  pick = { "...##", "..###", "..##.", ".#...", "#....", "#...." },
  fit  = { "##.##", "#...#", ".....", ".....", "#...#", "##.##" },
}

-- A set holds the references of one sprite: { sprite, path, refs, saved }.
-- A reference is a window with an image, or waiting for one: { image, name,
-- bounds, zoom, cx, cy, fit, dlg, levels, ... }. path is nil while the sprite
-- has never been saved, and then the references stay in memory.
local sets = {}
local active  -- set of the active sprite
local busy    -- see exclusive()
local syncTimer, saveTimer, siteListener, commandListener

-- Comparing against a closed sprite can raise an error
local function sameSprite(a, b)
  local ok, eq = pcall(function() return a == b end)
  return ok and eq
end

local function isOpen(spr)
  return (pcall(function() return spr.width end))
end

local function round(v)
  return math.floor(v + 0.5)
end

local function clamp(v, lo, hi)
  return math.max(lo, math.min(v, hi))
end

-- <title>.references next to the sprite file, nil if it was never saved
local function pathFor(spr)
  local fn = spr.filename
  local dir = app.fs.filePath(fn)
  if dir == "" then return nil end
  return app.fs.joinPath(dir, app.fs.fileTitle(fn) .. Store.EXTENSION)
end

-- Aseprite asks before a script reads or writes files. Unless the user tells
-- it not to, it would ask again on every save.
local function explainPermissions()
  if prefs.permissionsExplained then return end
  prefs.permissionsExplained = true
  app.alert{ title="References", text={
    "Aseprite is going to ask whether References can read the clipboard",
    "and read and write its .references files. Allow it and check",
    "\"Don't show this specific alert again for this script\",",
    "or it will ask again every time an image is pasted or saved." } }
end

-- Dialogs that ask for permission or about a file being opened keep timers
-- running, and meanwhile the active sprite can be one that's about to go away:
-- sync() does nothing until fn is done.
local function exclusive(fn, ...)
  busy = true
  local results = table.pack(pcall(fn, ...))
  busy = false
  if not results[1] then error(results[2], 0) end
  return table.unpack(results, 2, results.n)
end

---------------------------------------------------------------- saving

-- A failure stops saving this set until the sprite is reopened or saved with
-- another name, instead of asking again on every change
local function saveSet(set, quiet)
  set.dirty = false
  if not set.path then return end
  for _, ref in ipairs(set.refs) do
    if ref.dlg then ref.bounds = ref.dlg.bounds end
  end
  if not quiet and #set.refs > 0 then explainPermissions() end
  local ok, result = pcall(Store.save, set.path, set.refs, set.saved)
  if ok then
    set.saved = result
  else
    set.path = nil
    if not quiet then
      app.alert{ title="References", text={
        "Couldn't save the references, they'll be lost when the sprite is closed:",
        tostring(result) } }
    end
  end
end

local function markDirty(set)
  set.dirty = true
  if not saveTimer.isRunning then saveTimer:start() end
end

local function saveDirty()
  saveTimer:stop()
  for _, set in ipairs(sets) do
    if set.dirty then saveSet(set) end
  end
end

---------------------------------------------------------------- images

-- 2x2 box filter: mixes each pixel with its neighbors on the right and below,
-- and then keeps every other pixel. Image:resize() alone wouldn't do: its
-- filter hardly mixes pixels when halving, mostly near the edges.
local function halved(img)
  local across = Image(img)
  across:drawImage(img, Point(-1, 0), 128)
  local half = Image(across)
  half:drawImage(across, Point(0, -1), 128)
  half:resize{ width=img.width // 2, height=img.height // 2 }
  return half
end

-- A copy in RGB of an image from the clipboard. It's only indexed or grayscale
-- if it was copied from a sprite in Aseprite.
local function toRGB(img, palette)
  if img.colorMode == ColorMode.RGB then return Image(img) end
  local pc = app.pixelColor
  local rgb = Image(img.width, img.height, ColorMode.RGB)
  if img.colorMode == ColorMode.GRAY then
    for it in img:pixels() do
      local c = it()
      local v = pc.grayaV(c)
      rgb:drawPixel(it.x, it.y, pc.rgba(v, v, v, pc.grayaA(c)))
    end
  else
    local colors = {}
    for i = 0, palette and #palette - 1 or -1 do
      local c = palette:getColor(i)
      colors[i] = pc.rgba(c.red, c.green, c.blue, c.alpha)
    end
    local mask = img.spec.transparentColor
    for it in img:pixels() do
      local i = it()
      if i ~= mask then rgb:drawPixel(it.x, it.y, colors[i] or 0) end
    end
  end
  return rgb
end

-- Not bigger than MAX_SIDE, to keep memory and file sizes reasonable
local function limited(img)
  while math.max(img.width, img.height) // 2 >= MAX_SIDE do img = halved(img) end
  local side = math.max(img.width, img.height)
  if side > MAX_SIDE then
    img:resize{ width=math.max(1, img.width * MAX_SIDE // side),
                height=math.max(1, img.height * MAX_SIDE // side),
                method="bilinear" }
  end
  return img
end

-- The image in the clipboard, nil if there's none or Aseprite wasn't allowed
-- to get it
local function clipboardImage()
  explainPermissions()
  local ok, img, palette = pcall(Store.clipboardImage)
  if ok and img then return limited(toRGB(img, palette)) end
end

local function flatten(spr)
  local img = Image(spr.width, spr.height, ColorMode.RGB)
  img:drawSprite(spr, 1)
  return img
end

-- The first frame of a file, flattened. Image{ fromFile } isn't used because it
-- closes the sprite if that file was open, and shows a progress window that
-- runs timers while the file is the active sprite. This also adds the file to
-- the recent files, like opening it does. Returns nil if it can't be opened.
local function imageFromFile(filename)
  filename = app.fs.normalizePath(filename)
  for _, spr in ipairs(app.sprites) do
    if app.fs.normalizePath(spr.filename) == filename then
      return limited(flatten(spr))
    end
  end
  local previous = app.sprite
  app.command.OpenFile{ filename=filename, ui=false, oneframe=true }
  local opened = app.sprite
  if not opened or opened == previous then return nil end
  local img = limited(flatten(opened))
  opened:close()
  if previous then app.sprite = previous end
  return img
end

-- Halved copies of the image, made as they're needed. Shrinking is done from
-- the first one that's still big enough: it looks better and takes less time.
local function levelFor(ref, zoom)
  local img = ref.image
  local level = img
  local i = 1
  ref.levels = ref.levels or { img }
  while level.width // 2 >= img.width * zoom and level.height // 2 >= img.height * zoom do
    local nextLevel = ref.levels[i + 1]
    if not nextLevel then
      nextLevel = halved(level)
      ref.levels[i + 1] = nextLevel
    end
    level, i = nextLevel, i + 1
  end
  return level
end

---------------------------------------------------------------- view

-- Whole numbers above 1 keep pixel art crisp
local function shownZoom(ref)
  return ref.zoom >= 1 and round(ref.zoom) or ref.zoom
end

local function fitZoom(ref)
  local z = math.min(ref.vw / ref.image.width, ref.vh / ref.image.height)
  return z >= 1 and math.floor(z) or z
end

local function titleOf(ref)
  if not ref.image then return "Reference" end
  return string.format("%s - %d%%", ref.name, round(shownZoom(ref) * 100))
end

local function updateTitle(ref)
  local title = titleOf(ref)
  if title ~= ref.title then
    ref.title = title
    ref.dlg:modify{ title=title }
  end
end

local function fit(ref)
  ref.fit = true
  ref.zoom = fitZoom(ref)
  ref.cx, ref.cy = ref.image.width / 2, ref.image.height / 2
end

-- Moves the view so the image is always under its center
local function panTo(ref, cx, cy)
  ref.fit = false
  ref.cx = clamp(cx, 0, ref.image.width)
  ref.cy = clamp(cy, 0, ref.image.height)
end

-- Keeps the image pixel under (x, y) in place. Zooming out as far as a big
-- image goes is the same as fitting it; small ones can go down to 100%.
local function zoomAt(ref, x, y, factor)
  local before = shownZoom(ref)
  local ix = ref.cx + (x - ref.vw / 2) / before
  local iy = ref.cy + (y - ref.vh / 2) / before
  local smallest = math.min(fitZoom(ref), 1)
  ref.zoom = clamp(ref.zoom * factor, smallest, MAX_ZOOM)
  if ref.zoom == fitZoom(ref) then
    fit(ref)
  else
    local after = shownZoom(ref)
    panTo(ref, ix - (x - ref.vw / 2) / after, iy - (y - ref.vh / 2) / after)
  end
end

local function imagePixelAt(ref, x, y)
  local z = shownZoom(ref)
  local ix = math.floor(ref.cx + (x - ref.vw / 2) / z)
  local iy = math.floor(ref.cy + (y - ref.vh / 2) / z)
  if ix >= 0 and iy >= 0 and ix < ref.image.width and iy < ref.image.height then
    return ref.image:getPixel(ix, iy)
  end
end

local function pickColor(ref, ev)
  local c = imagePixelAt(ref, ev.x, ev.y)
  local pc = app.pixelColor
  if not c or pc.rgbaA(c) == 0 then return end
  local color = Color{ r=pc.rgbaR(c), g=pc.rgbaG(c), b=pc.rgbaB(c) }
  if ev.button == MouseButton.RIGHT then
    app.bgColor = color
  else
    app.fgColor = color
  end
end

---------------------------------------------------------------- painting

local function drawChecker(gc, ref, rc)
  local cols, rows = math.ceil(rc.width / CELL), math.ceil(rc.height / CELL)
  local img = ref.checker
  if not img or img.width ~= cols or img.height ~= rows then
    img = Image(cols, rows)
    for it in img:pixels() do
      it((it.x + it.y) % 2 == 0 and CHECKER_A or CHECKER_B)
    end
    ref.checker = img
  end
  gc:save()
  gc:beginPath()
  gc:rect(rc)
  gc:clip()
  gc:drawImage(img, img.bounds, Rectangle(rc.x, rc.y, cols * CELL, rows * CELL))
  gc:restore()
end

-- Only the part of the image in view is drawn. GraphicsContext:drawImage()
-- scales without filtering, fine to enlarge pixels but bad for shrinking
-- photos, so when zoomed out that part is resampled first.
local function paintImage(gc, ref)
  local zoom = shownZoom(ref)
  local left, top = ref.vw / 2 - ref.cx * zoom, ref.vh / 2 - ref.cy * zoom
  local level = zoom >= 1 and ref.image or levelFor(ref, zoom)
  local sx = zoom * ref.image.width / level.width
  local sy = zoom * ref.image.height / level.height
  local x0, y0 = math.max(0, math.floor(-left / sx)), math.max(0, math.floor(-top / sy))
  local x1 = math.min(level.width, math.ceil((ref.vw - left) / sx))
  local y1 = math.min(level.height, math.ceil((ref.vh - top) / sy))
  local dx, dy = round(left + x0 * sx), round(top + y0 * sy)
  local dw, dh = round(left + x1 * sx) - dx, round(top + y1 * sy) - dy
  if x1 <= x0 or y1 <= y0 or dw <= 0 or dh <= 0 then return end

  local src = Rectangle(x0, y0, x1 - x0, y1 - y0)
  local dst = Rectangle(dx, dy, dw, dh)
  drawChecker(gc, ref, dst)
  if zoom >= 1 then
    gc:drawImage(level, src, dst)
    return
  end
  local key = table.concat({ level.width, x0, y0, x1, y1, dw, dh }, ",")
  if ref.partKey ~= key then
    local part = Image(level, src)
    part:resize{ width=dw, height=dh, method="bilinear" }
    ref.part, ref.partKey = part, key
  end
  gc:drawImage(ref.part, dx, dy)
end

local function paintText(gc, text, x, y)
  local size = gc:measureText(text)
  gc.color = Color{ r=0, g=0, b=0, a=160 }
  gc:fillRect(Rectangle(x - 2, y - 1, size.width + 4, size.height + 2))
  gc.color = Color{ r=255, g=255, b=255 }
  gc:fillText(text, x, y)
end

local function paintButtons(gc, ref)
  local theme = app.theme
  local x = gc.width - BUTTON_MARGIN - #BUTTONS * (BUTTON_W + 1) + 1
  ref.buttons = {}
  for _, b in ipairs(BUTTONS) do
    local rc = Rectangle(x, BUTTON_MARGIN, BUTTON_W, BUTTON_H)
    local on = ref.pressed == b.key or (b.key == "fit" and ref.fit) or
               (b.key == "pick" and ref.pick)
    gc:drawThemeImage(on and "window_button_selected" or "window_button_normal",
                      Point(rc.x, rc.y))
    gc.color = on and theme.color.button_selected_text or theme.color.button_normal_text
    for j, row in ipairs(ICONS[b.key]) do
      for i = 1, #row do
        if row:sub(i, i) == "#" then
          gc:fillRect(Rectangle(rc.x + 1 + i, rc.y + 1 + j, 1, 1))
        end
      end
    end
    table.insert(ref.buttons, { key=b.key, tip=b.tip, rect=rc })
    x = x + BUTTON_W + 1
  end
end

local function paint(ref, ev)
  local gc = ev.context
  ref.vw, ref.vh = gc.width, gc.height
  gc.color = SURROUND
  gc:fillRect(Rectangle(0, 0, gc.width, gc.height))
  -- The canvas has no size until the window is laid out
  if gc.width <= 0 or gc.height <= 0 then return end
  if not ref.image then
    local text = ref.tip or ((app.os.macos and "Cmd" or "Ctrl") .. "+V to paste an image")
    local size = gc:measureText(text)
    paintText(gc, text, (gc.width - size.width) // 2, (gc.height - size.height) // 2)
    return
  end
  if ref.fit then fit(ref) end
  updateTitle(ref)
  paintImage(gc, ref)
  paintButtons(gc, ref)
  if ref.tip then paintText(gc, ref.tip, 4, gc.height - gc:measureText(ref.tip).height - 3) end
end

---------------------------------------------------------------- windows

local openWindow  -- defined below, windows open others when pasting

-- Bounds moved and shrunk as needed to fit in the main window
local function fitInWindow(b)
  local ok, rc = pcall(function()
    local w = math.min(b.width, app.window.width)
    local h = math.min(b.height, app.window.height)
    return Rectangle(math.max(0, math.min(b.x, app.window.width - w)),
                     math.max(0, math.min(b.y, app.window.height - h)), w, h)
  end)
  if ok then return rc end
end

-- Resizes the window to give the view this size. The canvas starts at MIN_VIEW
-- if it hasn't been painted yet.
local function resizeView(ref, w, h)
  local dlg = ref.dlg
  local b = dlg.bounds
  b.width = b.width + w - (ref.vw or MIN_VIEW)
  b.height = b.height + h - (ref.vh or MIN_VIEW)
  dlg.bounds = fitInWindow(b) or b
  ref.vw, ref.vh = w, h
end

-- The window takes the shape of its image, so the view has no empty bands
local function shapeWindow(ref)
  local img = ref.image
  local s = WINDOW_SIDE / math.max(img.width, img.height)
  resizeView(ref, math.max(MIN_VIEW, round(img.width * s)),
             math.max(MIN_VIEW, round(img.height * s)))
end

-- Gives an image to a reference waiting for one
local function setImage(set, ref, img, name)
  ref.image, ref.name, ref.fit = img, name, true
  ref.zoom, ref.cx, ref.cy = 1, img.width / 2, img.height / 2
  local dlg = ref.dlg
  dlg:modify{ id="paste", visible=false }
  dlg:modify{ id="file", visible=false }
  shapeWindow(ref)
  dlg:repaint()
  markDirty(set)
end

local function removeRef(set, ref)
  for i, r in ipairs(set.refs) do
    if r == ref then
      table.remove(set.refs, i)
      break
    end
  end
  markDirty(set)
end

local function addRef(set)
  local ref = {}
  local last = set.refs[#set.refs]
  local origin = last and last.dlg and last.dlg.bounds
  table.insert(set.refs, ref)
  openWindow(set, ref)
  resizeView(ref, EMPTY_W, EMPTY_H)
  if origin then
    local b = ref.dlg.bounds
    b.x, b.y = origin.x + CASCADE, origin.y + CASCADE
    ref.dlg.bounds = fitInWindow(b) or b
  end
  return ref
end

-- Fills `ref` if it's waiting for an image, or else a new window
local function paste(set, ref)
  local img = clipboardImage()
  if not img then
    if ref then
      ref.tip = "Couldn't get an image from the clipboard"
      ref.dlg:repaint()
    end
    return
  end
  if not ref or ref.image then ref = addRef(set) end
  setImage(set, ref, img, "Pasted")
end

local function openFile(set, ref, filename)
  if not filename or filename == "" then return end
  local ok, img = exclusive(pcall, imageFromFile, filename)
  if ok and img then
    setImage(set, ref, img, app.fs.fileTitle(filename))
  else
    app.alert{ title="References", text={ "Couldn't open " .. filename } }
  end
end

local function isInside(rc, x, y)
  return x >= rc.x and y >= rc.y and x < rc.x + rc.width and y < rc.y + rc.height
end

local function buttonAt(ref, x, y)
  for _, b in ipairs(ref.buttons or {}) do
    if isInside(b.rect, x, y) then return b end
  end
end

local function setCursor(ref, cursor)
  if ref.cursor ~= cursor then
    ref.cursor = cursor
    ref.dlg:modify{ id="view", mousecursor=cursor }
  end
end

local function mouseMove(ref, ev)
  if not ref.image then
    if ref.tip then
      ref.tip = nil
      ref.dlg:repaint()
    end
    return
  end
  if ref.dragging then
    local z, d = shownZoom(ref), ref.dragging
    panTo(ref, d.cx - (ev.x - d.x) / z, d.cy - (ev.y - d.y) / z)
    ref.dlg:repaint()
    return
  end
  if ref.picking then
    pickColor(ref, ev)
    return
  end
  local button = buttonAt(ref, ev.x, ev.y)
  local tip = button and button.tip
  if button then
    setCursor(ref, MouseCursor.ARROW)
  else
    setCursor(ref, (ref.pick or ev.altKey) and MouseCursor.CROSSHAIR or MouseCursor.GRAB)
  end
  if tip ~= ref.tip then
    ref.tip = tip
    ref.dlg:repaint()
  end
end

-- The buttons act on release, like regular ones, and show as pressed while
-- held down. The canvas captures the mouse, so the release always arrives.
local function mouseDown(ref, ev)
  if not ref.image then return end
  local button = ev.button == MouseButton.LEFT and buttonAt(ref, ev.x, ev.y)
  if button then
    ref.pressed = button.key
    ref.dlg:repaint()
  elseif ref.pick or ev.altKey then
    ref.picking = true
    pickColor(ref, ev)
  else
    ref.dragging = { x=ev.x, y=ev.y, cx=ref.cx, cy=ref.cy }
    setCursor(ref, MouseCursor.GRABBING)
  end
end

local function mouseUp(ref, ev)
  ref.dragging, ref.picking = nil, nil
  local key = ref.pressed
  if key then
    ref.pressed = nil
    local button = buttonAt(ref, ev.x, ev.y)
    if button and button.key == key then
      if key == "fit" then fit(ref) else ref.pick = not ref.pick end
    end
  end
  if ref.image then
    setCursor(ref, (ref.pick or ev.altKey) and MouseCursor.CROSSHAIR or MouseCursor.GRAB)
    ref.dlg:repaint()
  end
end

local function wheel(ref, ev)
  if not ref.image or ev.deltaY == 0 then return end
  -- A mouse wheel gives single steps, a trackpad bigger and more frequent ones
  zoomAt(ref, ev.x, ev.y, WHEEL_FACTOR ^ -clamp(ev.deltaY, -2, 2))
  ref.dlg:repaint()
end

-- The reference a paste is meant for: one waiting for an image, or else the
-- one under the mouse. Nil if the image should go to the sprite as usual.
local function pasteTarget()
  local editor = app.editor
  local mouse = editor and editor.mousePos
  local under
  for _, ref in ipairs(active and active.refs or {}) do
    if ref.dlg then
      if not ref.image then return ref end
      if mouse and isInside(ref.dlg.bounds, mouse.x, mouse.y) then under = ref end
    end
  end
  return under
end

-- Pasting is caught here and not with onkeydown in the canvas: on macOS the
-- shortcut goes to the native menu, so the canvas wouldn't even see it and the
-- image would go to the sprite. Also, a canvas that handles keys takes the
-- focus, and then every other shortcut would need a click on the editor.
local function beforeCommand(ev)
  if ev.name ~= "Paste" or not app.clipboard.hasImage then return end
  local ref = pasteTarget()
  if ref then
    ev:stopPropagation()
    paste(active, ref)
  end
end

openWindow = function(set, ref)
  local dlg
  dlg = Dialog{
    title=titleOf(ref), autofit=0,
    onclose=function()
      -- closeWindow() clears ref.dlg, so this is the user closing the window
      if ref.dlg == dlg then
        ref.dlg = nil
        removeRef(set, ref)
      end
    end }
  dlg:canvas{ id="view", width=MIN_VIEW, height=MIN_VIEW,
              onpaint=function(ev) paint(ref, ev) end,
              onmousemove=function(ev) mouseMove(ref, ev) end,
              onmousedown=function(ev) mouseDown(ref, ev) end,
              onmouseup=function(ev) mouseUp(ref, ev) end,
              onwheel=function(ev) wheel(ref, ev) end }
  dlg:newrow()
  dlg:button{ id="paste", text="&Paste", visible=not ref.image,
              onclick=function() paste(set, ref) end }
  dlg:file{ id="file", open=true, title="Open Reference Image", filetypes=FILE_TYPES,
            visible=not ref.image,
            onchange=function() openFile(set, ref, dlg.data.file) end }
  ref.dlg, ref.vw, ref.vh, ref.cursor, ref.tip = dlg, nil, nil, nil, nil
  dlg:show{ wait=false, bounds=ref.bounds and fitInWindow(ref.bounds) }
end

local function closeWindow(ref)
  local dlg = ref.dlg
  if not dlg then return end
  ref.bounds = dlg.bounds
  ref.dlg = nil
  dlg:close()
end

local function showWindows(set)
  for _, ref in ipairs(set.refs) do
    if not ref.dlg then openWindow(set, ref) end
  end
end

-- Keeps them in the set, unlike the user closing a window
local function hideWindows(set)
  for _, ref in ipairs(set.refs) do closeWindow(ref) end
end

---------------------------------------------------------------- sprites

-- After "Save As" the references are also kept next to the new file (the old
-- file keeps its own). This is also what happens the first time a sprite is
-- saved.
local function renamed(set)
  local path = pathFor(set.sprite)
  if path and path ~= set.path then
    set.path, set.saved = path, nil
    if #set.refs > 0 then markDirty(set) end
  end
end

local function newSet(spr)
  local set = { sprite=spr, path=pathFor(spr), refs={} }
  if set.path and app.fs.isFile(set.path) then
    explainPermissions()
    local ok, refs, saved = pcall(Store.load, set.path)
    if ok then
      set.refs, set.saved = refs, saved
    else
      -- Its references must not be overwritten with nothing
      set.path = nil
      app.alert{ title="References", text={ "Couldn't load the references:", tostring(refs) } }
    end
  end
  pcall(function()
    set.listener = spr.events:on("filenamechange", function() renamed(set) end)
  end)
  table.insert(sets, set)
  return set
end

local function setOf(spr)
  for _, set in ipairs(sets) do
    if sameSprite(set.sprite, spr) then return set end
  end
  return newSet(spr)
end

local function dropClosedSets()
  for i = #sets, 1, -1 do
    local set = sets[i]
    if set ~= active and not isOpen(set.sprite) then
      if set.dirty then saveSet(set) end
      table.remove(sets, i)
    end
  end
end

local function followActiveSprite()
  local spr = app.sprite
  if active and not sameSprite(active.sprite, spr) then
    hideWindows(active)
    saveSet(active)
    active = nil
  end
  dropClosedSets()
  if spr and not active then
    active = setOf(spr)
    if not prefs.hidden then showWindows(active) end
  end
end

-- Makes the windows follow the active sprite
local function sync()
  syncTimer:stop()
  if not busy then exclusive(followActiveSprite) end
end

-- For commands: the active sprite may have changed just now
local function currentSet()
  sync()
  return active
end

local function setHidden(hidden)
  prefs.hidden = hidden
  local set = currentSet()
  if not set then return end
  if hidden then
    hideWindows(set)
    saveSet(set)
  else
    showWindows(set)
  end
end

function init(plugin)
  if not app.isUIAvailable then return end
  prefs = plugin.preferences
  Store = dofile(app.fs.joinPath(plugin.path, "store.lua"))

  saveTimer = Timer{ interval=SAVE_DELAY, ontick=saveDirty }
  syncTimer = Timer{ interval=SYNC_DELAY, ontick=sync }
  siteListener = app.events:on("sitechange", function()
    if not syncTimer.isRunning then syncTimer:start() end
  end)
  commandListener = app.events:on("beforecommand", beforeCommand)

  plugin:newMenuGroup{ id="references_menu", title="References", group="view_canvas_helpers" }
  plugin:newCommand{
    id="ReferencesPaste",
    title="Paste as Reference",
    group="references_menu",
    onclick=function()
      setHidden(false)
      paste(currentSet())
    end,
    onenabled=function() return app.sprite ~= nil and app.clipboard.hasImage end,
  }
  plugin:newCommand{
    id="ReferencesNew",
    title="New Reference",
    group="references_menu",
    onclick=function()
      setHidden(false)
      addRef(currentSet())
    end,
    onenabled=function() return app.sprite ~= nil end,
  }
  plugin:newMenuSeparator{ group="references_menu" }
  plugin:newCommand{
    id="ReferencesShow",
    title="Show References",
    group="references_menu",
    onclick=function() setHidden(not prefs.hidden) end,
    onenabled=function() return app.sprite ~= nil end,
    onchecked=function() return not prefs.hidden end,
  }

  syncTimer:start()
end

function exit(plugin)
  if saveTimer then saveTimer:stop() end
  if syncTimer then syncTimer:stop() end
  if siteListener then app.events:off(siteListener) end
  if commandListener then app.events:off(commandListener) end
  for _, set in ipairs(sets) do
    hideWindows(set)
    saveSet(set, true)
    if set.listener then
      pcall(function() set.sprite.events:off(set.listener) end)
    end
  end
  sets, active, saveTimer, syncTimer, siteListener, commandListener = {}, nil, nil, nil, nil, nil
end
