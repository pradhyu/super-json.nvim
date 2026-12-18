-- Deterministic pure-Lua dataset generator for super-json.nvim DuckDB analytics demos.
-- Generates:
--   1. huge-claims-50k.json        (50,000 nested healthcare claims, ~14 MB)
--   2. monthly-batches/*.json      (4 JSON files x 1,000 rows = 4,000 claims, with schema evolution)
--   3. events-10k.jsonl            (10,000 NDJSON telemetry/API events)
--   4. mixed-logs/*.{json,jsonl}   (3 mixed JSON + JSONL files = 1,500 events)

local base = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
vim.fn.mkdir(base .. "/monthly-batches", "p")
vim.fn.mkdir(base .. "/mixed-logs", "p")

math.randomseed(20261217)

local first_names = { "Alice", "Bob", "Priya", "Carlos", "Maya", "Liam", "Nora", "David", "Sofia", "Kenji", "Amara", "Elena" }
local last_names = { "Smith", "Jones", "Patel", "Diaz", "Lin", "ONeil", "Kim", "Brown", "Garcia", "Sato", "Okafor", "Volkov" }
local states = { "CA", "NY", "TX", "FL", "IL", "WA", "MA", "CO", "GA", "NC" }
local plans = { "PPO-Gold", "HMO-Silver", "EPO-Platinum", "HDHP-Bronze", "Medicare-Adv" }
local providers = {
  { npi = "1234567890", name = "Dr. Marcus", specialty = "Cardiology", network = "IN" },
  { npi = "2345678901", name = "Dr. Weaver", specialty = "Orthopedics", network = "IN" },
  { npi = "3456789012", name = "Dr. Chen", specialty = "Internal Med", network = "IN" },
  { npi = "4567890123", name = "Dr. Alvarez", specialty = "Oncology", network = "OUT" },
  { npi = "5678901234", name = "Dr. Patel", specialty = "Neurology", network = "IN" },
  { npi = "6789012345", name = "Dr. Brooks", specialty = "Dermatology", network = "OUT" },
}
local dx_pool = { "I10", "E11.9", "M54.5", "J45.909", "F41.1", "K21.9", "N18.3", "E78.5", "G43.909", "J18.9" }
local statuses = { "PAID", "PAID", "PAID", "PAID", "PENDING", "PENDING", "DENIED", "APPEALED" }

local function make_claim_json(idx, month, extra_auth)
  local fn = first_names[(idx % #first_names) + 1]
  local ln = last_names[((idx * 7) % #last_names) + 1]
  local st = states[((idx * 3) % #states) + 1]
  local pl = plans[((idx * 5) % #plans) + 1]
  local pr = providers[((idx * 11) % #providers) + 1]
  local status = statuses[((idx * 13) % #statuses) + 1]
  local age = 19 + ((idx * 17) % 68)
  local day = 1 + (idx % 28)
  local amount = math.floor((35 + ((idx * 97) % 2450) + (idx % 99) / 100) * 100) / 100
  local copay = (pr.network == "IN") and (15 + (idx % 4) * 10) or (60 + (idx % 5) * 20)
  local dx1 = dx_pool[(idx % #dx_pool) + 1]
  local dx2 = dx_pool[((idx * 3 + 2) % #dx_pool) + 1]
  local dx_json = (idx % 3 == 0)
    and string.format('["%s","%s","%s"]', dx1, dx2, dx_pool[((idx + 5) % #dx_pool) + 1])
    or ((idx % 2 == 0) and string.format('["%s","%s"]', dx1, dx2) or string.format('["%s"]', dx1))
  local extra = extra_auth and string.format(',"priorAuthId":"PA-%06d"', idx) or ""
  return string.format(
    '{"claimId":"CL-%06d","claimDate":"2026-%02d-%02d","status":"%s","amount":%.2f,"copay":%d,"patient":{"id":"P-%05d","name":"%s %s","age":%d,"state":"%s","plan":"%s"},"provider":{"npi":"%s","name":"%s","specialty":"%s","network":"%s"},"diagnosisCodes":%s%s}',
    idx, month, day, status, amount, copay,
    10000 + (idx % 8500), fn, ln, age, st, pl,
    pr.npi, pr.name, pr.specialty, pr.network,
    dx_json, extra
  )
end

-- 1. Huge 50,000-row nested JSON file
do
  local path = base .. "/huge-claims-50k.json"
  local f = assert(io.open(path, "w"))
  f:write("[\n")
  local N = 50000
  for i = 1, N do
    local month = 1 + (i % 12)
    f:write(make_claim_json(i, month, false))
    f:write(i < N and ",\n" or "\n")
  end
  f:write("]\n")
  f:close()
  print("Generated " .. path .. " (50,000 rows)")
end

-- 2. Multiple JSON files of same type in monthly-batches/ (with schema evolution in March)
for m = 1, 4 do
  local path = string.format("%s/monthly-batches/2026-%02d-claims.json", base, m)
  local f = assert(io.open(path, "w"))
  f:write("[\n")
  local N = 1000
  local base_id = (m - 1) * N
  for i = 1, N do
    f:write(make_claim_json(base_id + i, m, m == 3))
    f:write(i < N and ",\n" or "\n")
  end
  f:write("]\n")
  f:close()
  print("Generated " .. path .. " (1,000 rows)")
end

-- Helper for telemetry events
local services = { "auth-api", "claims-gateway", "billing-worker", "search-idx", "pdf-renderer", "notify-svc" }
local levels = { "INFO", "INFO", "INFO", "INFO", "INFO", "WARN", "WARN", "ERROR" }
local regions = { "us-east-1", "us-west-2", "eu-central-1", "ap-south-1" }
local tiers = { "free", "pro", "enterprise" }
local codes = { 200, 200, 200, 200, 201, 204, 400, 401, 404, 429, 500, 503 }

local function make_event_json(idx, region_override)
  local svc = services[(idx % #services) + 1]
  local lvl = levels[((idx * 5) % #levels) + 1]
  local reg = region_override or regions[((idx * 3) % #regions) + 1]
  local tier = tiers[((idx * 7) % #tiers) + 1]
  local status = (lvl == "ERROR") and ((idx % 2 == 0) and 500 or 503) or codes[(idx % #codes) + 1]
  local latency = (lvl == "ERROR") and (350 + (idx * 29) % 1800) or (8 + (idx * 19) % 240)
  local hour = (idx % 24)
  local min = ((idx * 3) % 60)
  local sec = ((idx * 7) % 60)
  local err_field = (lvl == "ERROR") and string.format('"ERR_%d"', status) or "null"
  return string.format(
    '{"eventId":"EV-%06d","timestamp":"2026-12-17T%02d:%02d:%02dZ","service":"%s","level":"%s","region":"%s","statusCode":%d,"latencyMs":%d,"user":{"id":"U-%04d","tier":"%s"},"tags":["%s","%s"],"errorCode":%s}',
    idx, hour, min, sec, svc, lvl, reg, status, latency,
    100 + (idx % 1200), tier, svc, reg, err_field
  )
end

-- 3. 10,000-row JSONL / NDJSON file
do
  local path = base .. "/events-10k.jsonl"
  local f = assert(io.open(path, "w"))
  for i = 1, 10000 do
    f:write(make_event_json(i, nil) .. "\n")
  end
  f:close()
  print("Generated " .. path .. " (10,000 JSONL rows)")
end

-- 4. Mixed folder (.jsonl + .json in mixed-logs/)
do
  local p1 = base .. "/mixed-logs/api-east.jsonl"
  local f1 = assert(io.open(p1, "w"))
  for i = 1, 500 do
    f1:write(make_event_json(i, "us-east-1") .. "\n")
  end
  f1:close()

  local p2 = base .. "/mixed-logs/api-west.jsonl"
  local f2 = assert(io.open(p2, "w"))
  for i = 501, 1000 do
    f2:write(make_event_json(i, "us-west-2") .. "\n")
  end
  f2:close()

  local p3 = base .. "/mixed-logs/api-eu.json"
  local f3 = assert(io.open(p3, "w"))
  f3:write("[\n")
  for i = 1001, 1500 do
    f3:write(make_event_json(i, "eu-central-1"))
    f3:write(i < 1500 and ",\n" or "\n")
  end
  f3:write("]\n")
  f3:close()
  print("Generated mixed-logs/ (api-east.jsonl + api-west.jsonl + api-eu.json = 1,500 rows)")
end
