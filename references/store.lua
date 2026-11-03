-- Reference files for References. A .references file is MAGIC followed by one
-- record per reference (see VIEW and RECORD): window bounds, view (zoom, center
-- of the view in image pixels, whether it fits the window), name, image size
-- and its RGBA pixels (Image.bytes).
--
-- Pixels aren't saved as PNG, even though it would take less space, because
-- the only way back from a PNG is opening it like File > Open does: its path
-- would end up in the recent files every time a sprite is opened.
--
-- Every file and clipboard access lives in this file: Aseprite asks for
-- permission per script, so the user is only asked about this one.

local S = {}

S.EXTENSION = ".references"

local MAGIC = "AseReferences 1\n"
-- x, y, width, height, zoom, cx, cy, fit, name, image width, image height
local VIEW = "<i4i4i4i4dddBs2i4i4"
local RECORD = VIEW .. "s4"  -- ... pixels

local function open(path, mode)
  local f, err = io.open(path, mode)
  if not f then error(err, 0) end
  return f
end

local function packView(ref)
  local b = ref.bounds or Rectangle()
  return string.pack(VIEW, b.x, b.y, b.width, b.height, ref.zoom, ref.cx, ref.cy,
                     ref.fit and 1 or 0, ref.name, ref.image.width, ref.image.height)
end

-- Saving is skipped when this hasn't changed. The pixels aren't needed: a
-- reference never changes its image.
local function signature(refs)
  local views = {}
  for _, ref in ipairs(refs) do
    if ref.image then table.insert(views, packView(ref)) end
  end
  return table.concat(views)
end

-- Returns the references in the file, with no window yet, and a signature to
-- give to S.save(). A crash while writing can leave a partial record at the
-- end; the ones before it are kept.
function S.load(path)
  local f = open(path, "rb")
  local data = f:read("a")
  f:close()
  if data:sub(1, #MAGIC) ~= MAGIC then
    error(path .. " is not a references file", 0)
  end
  local refs, pos = {}, #MAGIC + 1
  while pos <= #data do
    local ok, x, y, w, h, zoom, cx, cy, fit, name, iw, ih, pixels, nextPos =
      pcall(string.unpack, RECORD, data, pos)
    if not ok then break end
    local image = Image(iw, ih, ColorMode.RGB)
    image.bytes = pixels
    table.insert(refs, {
      image=image, name=name, zoom=zoom, cx=cx, cy=cy, fit=fit == 1,
      bounds=w > 0 and Rectangle(x, y, w, h) or nil })
    pos = nextPos
  end
  return refs, signature(refs)
end

-- Writes the references with an image, or removes the file if there are none.
-- Nothing is done if the result would match `previous`, the signature from
-- the last load or save. Returns the new signature.
function S.save(path, refs, previous)
  local sig = signature(refs)
  if sig == previous then return sig end
  if sig == "" then
    if app.fs.isFile(path) then
      local ok, err = os.remove(path)
      if not ok then error(err, 0) end
    end
    return sig
  end
  local f = open(path, "wb")
  local ok, err = f:write(MAGIC)
  for _, ref in ipairs(refs) do
    if ok and ref.image then
      ok, err = f:write(packView(ref), string.pack("<s4", ref.image.bytes))
    end
  end
  f:close()
  if not ok then error(err, 0) end
  return sig
end

-- The image in the clipboard and its palette, needed if it's indexed. Reading
-- it, unlike asking app.clipboard.hasImage, needs permission.
function S.clipboardImage()
  local content = app.clipboard.content
  return content.image, content.palette
end

return S
