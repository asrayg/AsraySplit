# Filter sets

The before/after photos the photo filters were made from. Each look in
`AsraySplit/Resources/Filters/photo_filters.json` comes from the pair with the same name:

| Look | Before | After | Notes |
|---|---|---|---|
| Rainforest | `before/rainforest.jpg` | `after/rainforest.jpg` | Daylight, forest, 4 people |
| Nightlife | `before/nightlife.jpg` | `after/nightlife.jpg` | Warm club light, 3 people |
| Snow Day | `before/snow_day.jpg` | `after/snow_day.jpg` | Dog indoors, snowy window |
| Neon Glow | `before/neon_glow.jpg` | `after/neon_glow.jpg` | Purple/blue club light, 2 people |
| Old Town | `before/old_town.jpg` | `after/old_town.jpg` | Colourful street, daylight, 1 person |
| Beach Sunset | — | — | Made from supplied `.cube` files; no before/after pair here |
| Food | — | — | No filter (photo left as is) |

- The files are the originals as sent, unchanged. The "after" photos are cropped or resized versions of the "before"
  shots; the fitting step lines them up.
- To add a look: put the pair here with the same file name in both folders, then fit its `.cube` files and add it to
  `photo_filters.json` (see `docs/CURRENT_STATE.md`, "Photo filters").
- None of these files are in the app bundle (the app target only builds `AsraySplit/`).
