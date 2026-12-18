# `super-json.nvim` DuckDB Analytics Demo Datasets

Generated deterministically via `nvim --headless -u NONE -c "luafile examples/analytics-demo/generate.lua" -c "qa!"`.

## Datasets Included

| Path | Format | Size | Rows | Highlights |
| :--- | :--- | ---: | ---: | :--- |
| `huge-claims-50k.json` | JSON Array | ~15 MB | 50,000 | Deep nested `patient.*` & `provider.*` structs + `diagnosisCodes[]` array |
| `monthly-batches/` | 4 × `.json` | ~1.3 MB | 4,000 | Same-type folder batch (`2026-01`..`04`) + March `priorAuthId` schema evolution (`union_by_name=true`) |
| `events-10k.jsonl` | JSONL / NDJSON | ~2.4 MB | 10,000 | Newline-delimited API/telemetry logs with `user.*`, `tags[]`, `latencyMs`, `errorCode` |
| `mixed-logs/` | `.jsonl` + `.json` | ~364 KB | 1,500 | Mixed `api-east.jsonl`, `api-west.jsonl`, and `api-eu.json` loaded together with `_file` |

## Try These Commands in Neovim

```vim
" 1. Huge 50,000-row JSON in CSV-style 2D table view (instant windowed scrolling!)
:SuperJson table ~/git/super-json.nvim/examples/analytics-demo/huge-claims-50k.json

" 2. All 4 monthly JSON files in one DuckDB table (with _file & union_by_name)
:SuperJson dir ~/git/super-json.nvim/examples/analytics-demo/monthly-batches

" 3. 10,000-row JSONL / NDJSON telemetry log
:SuperJson table ~/git/super-json.nvim/examples/analytics-demo/events-10k.jsonl

" 4. Mixed .json + .jsonl folder
:SuperJson dir ~/git/super-json.nvim/examples/analytics-demo/mixed-logs
```

## Fun Inside the Table View

- Press **`f`** on `status` or `provider.specialty` → Excel-style AutoFilter with exact counts across all 50,000 rows
- Press **`gv`** on `patient.state` or `_file` → Instant Value Frequency histogram (`<CR>` filters to that bucket)
- Press **`gs`** → DuckDB native `SUMMARIZE` (min, q25, median, q75, avg, stddev, null%, distinct across every column)
- Move to `diagnosisCodes` and press **`u`** → `UNNEST` array into rows (`<BS>` pops back)
- Press **`d`** / **`D`** → Adjust `STRUCT` dot-flattening depth live
- Press **`gq`** → Live DuckDB SQL Playground! Try:

```sql
SELECT
  "provider.specialty" AS specialty,
  status,
  COUNT(*) AS claims,
  ROUND(SUM(amount), 2) AS total_amount,
  ROUND(MEDIAN(amount), 2) AS median_amount
FROM flat_data
GROUP BY ALL
ORDER BY total_amount DESC;
```
