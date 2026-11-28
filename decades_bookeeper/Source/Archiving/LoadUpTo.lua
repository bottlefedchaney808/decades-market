local allCompletedCallbacks = {}
local allStatusCallbacks = {}
local frame = nil

local function LoadNextArchive(frame)
  local archiveTime = decades_bookeeper_ARCHIVE_TIMES[frame.index]
  decades_bookeeper.State.Archive:Open("SometimesLocked", decades_bookeeper.Constants.STORE_PREFIX .. archiveTime, true)
  for _, callback in ipairs(allStatusCallbacks) do
    callback(#decades_bookeeper_ARCHIVE_TIMES - frame.index + 1, #decades_bookeeper_ARCHIVE_TIMES)
  end

  frame.index = frame.index - 1
  if frame.index <= 0 or archiveTime <= frame.targetTime then
    frame:SetScript("OnUpdate", nil)
    decades_bookeeper.State.MinTimeLoaded = math.min(frame.targetTime, archiveTime)

    decades_bookeeper.State.LoadedAllStores = true
    for _, callback in ipairs(allCompletedCallbacks) do
      callback()
    end
    allCompletedCallbacks = {}
    allStatusCallbacks = {}
  end
end

function decades_bookeeper.Archiving.LoadUpTo(minTime, completedCallback, statusCallback)
   -- Include a bit earlier so that the item link determination in
   -- decades_bookeeper.GetItemInfo works without any extra lag
  minTime = minTime - decades_bookeeper.Constants.LINK_INTERVAL

  if decades_bookeeper.Archiving.IsLoadedUpTo(minTime) then
    if completedCallback ~= nil then
      completedCallback()
    end
    return
  end

  if completedCallback ~= nil then
    table.insert(allCompletedCallbacks, completedCallback)
  end

  if statusCallback ~= nil then
    table.insert(allStatusCallbacks, statusCallback)
  end

  if frame ~= nil then
    frame.targetTime = math.min(frame.targetTime, minTime)
    frame:SetScript("OnUpdate", LoadNextArchive)
    return
  end

  frame = CreateFrame("FRAME")

  frame.index = #decades_bookeeper_ARCHIVE_TIMES
  for _, callback in ipairs(allStatusCallbacks) do
    callback(0, #decades_bookeeper_ARCHIVE_TIMES)
  end
  frame.targetTime = minTime

  frame:SetScript("OnUpdate", LoadNextArchive)
end

function decades_bookeeper.Archiving.IsLoadedUpTo(minTime)
  return decades_bookeeper.State.MinTimeLoaded <= minTime or (frame and frame.index == 0)
end
