-- lua/lumozy.lua —— 吳語拼音文輸入法（蘇滬混合腔羅馬字）核心組件
--
-- 由 wugniu_lumozy.schema.yaml 直接引用，弗需要在 rime.lua 裏向註冊：
--   lua_processor@*lumozy*case_processor   排在 speller 之前
--   lua_filter@*lumozy*romazy_filter       排在 simplifier 之後
--
-- 原理（學昭明語 romanization_input 个做法）：
--   方案照常走漢字詞典（wugniu_suwu），script_translator 个候選
--   TEXT 是漢字、COMMENT 是帶聲調个原始音節碼（spelling_hints）。
--   過濾器拿 COMMENT 按正字法折成拼音文，擔 TEXT 搭佢互換：
--   輸出＝拼音文，註釋＝漢字。聲調搭小撇全從原始碼即時計算。

local M = {}

-- ============ 大小寫記憶 ============
-- 用戶實際敲鍵个原大小寫串，搭 context.input 逐字對齊。
-- 祇有長度搭內容（小寫化後）完全吻合辰光纔好用於還原大小寫。
local orig_input = ''

local function orig_valid(inp)
  return #orig_input == #inp and orig_input:lower() == inp
end

-- 每趟按鍵前先對齊：回退鍵縮短就截斷（保留已知字形），
-- 前綴上屏等失聯就以小寫重建，之後新敲个字母繼續跟蹤。
local function resync(inp)
  if inp == '' then
    orig_input = ''
  elseif #orig_input >= #inp and orig_input:lower():sub(1, #inp) == inp then
    orig_input = orig_input:sub(1, #inp)
  else
    orig_input = inp
  end
end

-- ============ 蘇滬混合腔拼音文正字法 ============
-- 詞首音節按聲母搭聲調決定小撇（一律 U+0027）：
--   調 1                          → 詞前加 '   雞排 ci1ba2 → 'ciba
--   聲母 m/n/l/gn 配調 3/5/7      → 聲母後加 ' 美好 me3hau3 → m'ehau
--   成音節鼻音 m/n/ng 配陰調      → 音節前加 ' 嗯 n3 → 'n
--   其餘（調 2/4/6/8 等）         → 弗標       作興 tsoq7shin1 → tsoqshin
-- 輸出弗帶聲調數字，詞內音節連寫，詞搭詞之間用空格。

local YIN = { [1] = true, [3] = true, [5] = true, [7] = true }
local MLG = { m = true, n = true, l = true, gn = true }

local function first_syllable(body, tone)
  if body == 'm' or body == 'n' or body == 'ng' then
    if YIN[tone] then return "'" .. body end
    return body
  end
  if tone == 1 then
    return "'" .. body
  end
  if tone == 3 or tone == 5 or tone == 7 then
    local ini = body:match('^gn') or body:match('^ng')
      or body:match('^gh') or body:match('^[a-z]')
    if MLG[ini] then
      local rest = body:sub(#ini + 1)
      if rest == '' then return "'" .. body end
      return ini .. "'" .. rest
    end
  end
  return body
end

-- forms: 無調字母數組（一組＝一個詞），tone1: 該詞首音節聲調
local function word_from_forms(forms, tone1)
  if #forms == 0 then return nil end
  forms[1] = first_syllable(forms[1], tone1)
  return table.concat(forms)
end

-- ============ u 韻變體音節 ============
-- 詞典原碼（左）→ 變體（右）。敲變體同樣出字，輸出保留變體字形：
-- 地圖 di6du2 敲 didu 出 didu，敲 didou 出 didou。
-- 輸入匹配靠 schema 裏向 derive/u/ou/、derive/wu/ghou/（基底方案自帶）。
local VARIANT = {
  wu = 'ghou', u = 'ou',
  tu = 'tou', thu = 'thou', du = 'dou',
  nu = 'nou', lu = 'lou',
  ku = 'kou', khu = 'khou', gu = 'gou', ngu = 'ngou', hu = 'hou',
  tsu = 'tsou', tshu = 'tshou', su = 'sou', zu = 'zou',
}

-- 拿敲入字母串 t 逐音節匹配：每只音節吃掉原式或者變體式个字母。
-- 成功返回逐音節採用式个數組；弗落返回 nil（輸出退回原式）。
local function match_variant(bare, t)
  local n = #bare
  local chosen = {}
  local function walk(i, pos)
    if i > n then return pos == #t + 1 end
    local s = bare[i]
    if t:sub(pos, pos + #s - 1) == s then
      chosen[i] = s
      if walk(i + 1, pos + #s) then return true end
    end
    local v = VARIANT[s]
    if v and t:sub(pos, pos + #v - 1) == v then
      chosen[i] = v
      if walk(i + 1, pos + #v) then return true end
    end
    return false
  end
  if not walk(1, 1) then return nil end
  return chosen
end

-- comment 形如 "beq7'sian1"（delimiter[0]＝撇號作音節分隔）。
-- 例外：字音表裏有幾條多字條目个碼弗按規範寫（音節之間嘸空格，
-- 例如 如何 naeq8han1、如何然 na6nen2），librime 會當佢一隻
-- 偽音節。此地按「字母＋末位聲調數字」重新切分，自動歸正成
-- 多音節——迭兩條就照詞个樣處理（naeqhan / nanen），弗必改詞典。
local function split_code(comment)
  local syls, cur = {}, ''
  for ch in comment:gmatch('.') do
    if ch == ' ' or ch == "'" then
      if cur ~= '' then
        syls[#syls + 1] = cur
        cur = ''
      end
    else
      cur = cur .. ch
      if ch:match('%d') then          -- 聲調數字＝音節結束
        syls[#syls + 1] = cur
        cur = ''
      end
    end
  end
  if cur ~= '' then syls[#syls + 1] = cur end
  return syls
end

local function is_code(comment)
  if comment == '' or comment:find("[^%a%d' ]") then return false end
  local syls = split_code(comment)
  if #syls == 0 then return false end
  for _, s in ipairs(syls) do
    if not s:match('^[a-z]+[1-8]$') then return false end
  end
  return true
end

-- ============ 全讀音展開（reverse db） ============
-- librime 个 DistinctTranslation 會擔同詞異碼个候選按文本去脫，
-- 同一個詞不管有幾套讀音編碼，到尾祇剩一碼到過濾器。
-- 所以此地用 reverse db 攞返原字（simplifier 之前）个全部讀音，
-- 按用戶實際敲入个字母逐字枚舉匹配个讀音組合，擔所有同輸入个
-- 拼音文寫法全部列出（弗單是首字同字母異調，還包括 fuzz/derive
-- 容差、u/ou 變體、後續音節个異讀）。
local rdb = nil
local rdb_failed = false
local readings_cache = {}

-- librime-lua 个 ReverseDb(file) 净照 user_data_dir 解析相对路径；
-- 安卓预编译免部署辰光 reverse.bin 摆拉 shared_data_dir/build 下，
-- 所以此地按候选路径逐个试：shared_data_dir/build 优先，再到
-- user_data_dir/build，并用一只必有个字验证真个读得着。
local function open_rdb()
  if rdb then return rdb end
  if rdb_failed then return nil end
  local paths, seen_p = {}, {}
  local function add(p)
    if p and p ~= '' and not seen_p[p] then
      seen_p[p] = true
      paths[#paths + 1] = p
    end
  end
  if type(rime_api) == 'table' then
    local ok_s, sd = pcall(function() return rime_api.get_shared_data_dir() end)
    if ok_s and sd and sd ~= '' then
      add(sd .. '/build/wugniu_suwu.reverse.bin')
    end
  end
  add('build/wugniu_suwu.reverse.bin')
  if type(rime_api) == 'table' then
    local ok_u, ud = pcall(function() return rime_api.get_user_data_dir() end)
    if ok_u and ud and ud ~= '' then
      add(ud .. '/build/wugniu_suwu.reverse.bin')
    end
  end
  for _, p in ipairs(paths) do
    local ok, db = pcall(ReverseDb, p)
    if ok and db then
      local ok_l, probe = pcall(function() return db:lookup('一') end)
      if ok_l and probe and probe ~= '' then
        rdb = db
        return rdb
      end
    end
  end
  rdb_failed = true
  log.warning('lumozy: reverse db 加載失敗，弗做全讀音展開 [' ..
    table.concat(paths, '; ') .. ']')
  return nil
end

local function char_readings(ch)
  local cached = readings_cache[ch]
  if cached then return cached end
  local list = {}
  if ch and ch ~= '' then
    local db = open_rdb()
    if db then
      local ok, v = pcall(function() return db:lookup(ch) end)
      if ok and v and v ~= '' then
        local seen = {}
        for s in v:gmatch('[^ ]+') do
          local b = s:gsub('[1-8]$', '')
          local tn = tonumber(s:match('[1-8]$') or '')
          if tn and b ~= '' and not seen[s] then
            seen[s] = true
            list[#list + 1] = { bare = b, tone = tn }
          end
        end
      end
    end
  end
  readings_cache[ch] = list
  return list
end

-- 音節个可敲拼寫集合：同 schema speller/algebra 一致（除脫簡拼 abbrev）。
-- 按規則順序逐輪作用於當前拼寫集合（同 librime Projection::Apply）。
local spell_cache = {}

local function spellings_for(bare)
  local cached = spell_cache[bare]
  if cached then return cached end
  local set = { [bare] = true }
  local list = { bare }
  local function apply(fn)
    local n = #list
    for i = 1, n do
      local r = fn(list[i])
      if r and r ~= '' and not set[r] then
        set[r] = true
        list[#list + 1] = r
      end
    end
  end
  -- fuzz/ts(h?)i/c$1i/
  apply(function(s)
    local r = s:gsub('tshi', 'chi'):gsub('tsi', 'ci')
    return r ~= s and r or nil
  end)
  -- fuzz/^(s|z)i/$1hi/
  apply(function(s)
    local p = s:sub(1, 2)
    if p == 'si' then return 'shi' .. s:sub(3) end
    if p == 'zi' then return 'zhi' .. s:sub(3) end
  end)
  -- fuzz/uoe/oe/, fuzz/woe/ghoe/
  apply(function(s) local r = s:gsub('uoe', 'oe'); return r ~= s and r or nil end)
  apply(function(s) local r = s:gsub('woe', 'ghoe'); return r ~= s and r or nil end)
  -- fuzz/aon/an/, fuzz/an/aon/
  apply(function(s) local r = s:gsub('aon', 'an'); return r ~= s and r or nil end)
  apply(function(s) local r = s:gsub('an', 'aon'); return r ~= s and r or nil end)
  -- fuzz/ieu/eu/
  apply(function(s) local r = s:gsub('ieu', 'eu'); return r ~= s and r or nil end)
  -- fuzz/(?<=[szhl])iu/i/
  apply(function(s) local r = s:gsub('([szhl])iu', '%1i'); return r ~= s and r or nil end)
  -- fuzz/mu/mo/
  apply(function(s) local r = s:gsub('mu', 'mo'); return r ~= s and r or nil end)
  -- fuzz/ueq/oq/, fuzz/weq/ghoq/
  apply(function(s) local r = s:gsub('ueq', 'oq'); return r ~= s and r or nil end)
  apply(function(s) local r = s:gsub('weq', 'ghoq'); return r ~= s and r or nil end)
  -- derive/u/ou/, derive/wu/ghou/
  apply(function(s) local r = s:gsub('u', 'ou'); return r ~= s and r or nil end)
  apply(function(s) local r = s:gsub('wu', 'ghou'); return r ~= s and r or nil end)
  -- fuzz/ae(?=q|h)/a/
  apply(function(s) local r = s:gsub('ae([qh])', 'a%1'); return r ~= s and r or nil end)
  -- fuzz/(?<=[szh])yu/y/
  apply(function(s) local r = s:gsub('([szh])yu', '%1y'); return r ~= s and r or nil end)
  -- derive/uen/un/
  apply(function(s) local r = s:gsub('uen', 'un'); return r ~= s and r or nil end)
  -- derive/^(c|j|gn|[csz]h)i(?=[aoue])/$1/
  apply(function(s)
    for _, p in ipairs({ 'gn', 'ch', 'sh', 'zh', 'c', 'j' }) do
      local pl = #p
      if s:sub(1, pl) == p and s:sub(pl + 1, pl + 1) == 'i' then
        local nxt = s:sub(pl + 2, pl + 2)
        if nxt ~= '' and nxt:match('[aoue]') then
          return p .. s:sub(pl + 2)
        end
      end
    end
  end)
  -- derive/^(.+)([iu])([aeou])([euonqh])$/$1$3$2$4/
  apply(function(s)
    if #s >= 4 then
      local c1 = s:sub(-3, -3)
      local c2 = s:sub(-2, -2)
      local c3 = s:sub(-1, -1)
      if c1:match('[iu]') and c2:match('[aeou]') and c3:match('[euonqh]') then
        return s:sub(1, #s - 3) .. c2 .. c1 .. c3
      end
    end
  end)
  spell_cache[bare] = list
  return list
end

local function utf8_chars(s)
  local out = {}
  for _, c in utf8.codes(s) do
    out[#out + 1] = utf8.char(c)
  end
  return out
end

-- 逐字枚舉所有讀音組合，要求拼寫首尾相接恰好等於敲入字母串 t。
-- counts 為分詞後每組字數；每組首音節按調類加小撇，組間空格。
local function expand_roms(chars, counts, t, max_results)
  local n = #chars
  if n == 0 then return {} end
  local opts = {}
  for i = 1, n do
    local rs = char_readings(chars[i])
    if #rs == 0 then return {} end
    local oi = {}
    for _, r in ipairs(rs) do
      oi[#oi + 1] = {
        bare = r.bare,
        tone = r.tone,
        spellings = spellings_for(r.bare),
      }
    end
    opts[i] = oi
  end
  local results, seen_r = {}, {}
  local tlen = #t
  local nodes, node_limit = 0, 50000
  local combo = {}
  local function emit()
    local parts = {}
    local start_i = 1
    for g = 1, #counts do
      local cnt = counts[g]
      local forms = {}
      for j = 1, cnt do
        local idx = start_i + j - 1
        local c = combo[idx]
        local f = c.bare
        if VARIANT[c.bare] == c.spelling then f = c.spelling end
        forms[j] = f
      end
      parts[#parts + 1] = word_from_forms(forms, combo[start_i].tone)
      start_i = start_i + cnt
    end
    local r = table.concat(parts, ' ')
    if not seen_r[r] then
      seen_r[r] = true
      results[#results + 1] = r
    end
  end
  local function dfs(i, pos)
    if #results >= max_results or nodes >= node_limit then return end
    nodes = nodes + 1
    if i > n then
      if pos == tlen + 1 then emit() end
      return
    end
    local oi = opts[i]
    for ri = 1, #oi do
      local r = oi[ri]
      local sp = r.spellings
      for si = 1, #sp do
        local s = sp[si]
        local sl = #s
        if pos + sl - 1 <= tlen and t:sub(pos, pos + sl - 1) == s then
          combo[i] = { bare = r.bare, tone = r.tone, spelling = s }
          dfs(i + 1, pos + sl)
          if #results >= max_results or nodes >= node_limit then return end
        end
      end
    end
  end
  dfs(1, 1)
  return results
end

-- ============ 大小寫還原 ============
-- 拿候選覆蓋个原大小寫輸入，按字母順序套到拼音文上；
-- 字母數對弗齊（簡拼等）就祇保首字母大寫。
local function apply_case(out, typed)
  if not typed or typed == '' then return out end
  local tl = {}
  for ch in typed:gmatch('%a') do tl[#tl + 1] = ch end
  if #tl == 0 then return out end
  local n_out = select(2, out:gsub('[a-z]', '%0'))
  if n_out == #tl then
    local i = 0
    return (out:gsub('[a-z]', function(c)
      i = i + 1
      if tl[i]:upper() == tl[i] then return c:upper() end
      return c
    end))
  end
  local first = typed:match('%a')
  if first and first:upper() == first then
    return (out:gsub('[a-z]', string.upper, 1))
  end
  return out
end

-- ============ 詞間空格（前導式＋預輸入提示）＋句首自動大寫 ============
-- 架構（v1.9）：選詞後向組編區推入一隻空格（push_input(' ')）。
-- 迭隻空格一物兩用：
--   1. 預輸入提示——組編框裏向看得見一隻空格符號，提醒用戶
--      「有隻空格待輸入，下個詞辰光自動上屏」；
--   2. 佢本生就是詞間分隔空格——下個詞个字母跟拉佝後頭進
--      組編區，上屏辰光一道出去（' word2）。
-- 標點打下去：清脫指示空格，標點緊貼詞後（word1,）；
-- 誤打空格也拉指示裏向，一道清脫（自動修正）；
-- 回車：清脫（行末弗留）；手動再敲空格：再挂一隻（多格距離）。
-- 句首自動大寫：會話起始、句末標點（. ! ?）、回車之後，下一詞
-- 首字母自動大寫；用戶親自敲个大寫永遠優先。
local cap_next = true
-- 點選候選（手機候選欄／鼠標）走 API 直選，弗產按鍵事件，處理器
-- 攔弗著。辦法：每趟按鍵開頭對 commit_history 檢查「未經處理个
-- 提交」（type 弗是 thru 个新記錄），補推指示空格。
local last_hist_text = nil
local ext_pending = false
local cap_lock = false
-- 粘滯 Shift：Shift 按下事件（安卓 Trime 个 Shift 係單獨一記鍵，
-- 字母本生弗帶掩碼）掛个記號，下一隻字母鍵按大寫處理
local shift_armed = false
-- 自最近句首點以來，本方案發出到正文个字符數：
-- 退格刪到 0，就等於回到句首，重新打開自動大寫
local chars_since_start = 0

-- 標點鍵：其後欠一隻空格
local PUNCT_KEYS = {
  [44] = true,  -- ,
  [46] = true,  -- .
  [59] = true,  -- ;
  [58] = true,  -- :
  [33] = true,  -- !
  [63] = true,  -- ?
  [47] = true,  -- /
  [39] = true,  -- '
}

-- 修飾層標點：安卓 Trime 个 ?! 等係 「Shift+符號」送个
-- （? = Shift+/，! = Shift+1），keycode 係下層字符。
local SHIFT_PUNCT = {
  [49] = '!', [50] = '@', [51] = '#', [52] = '$', [53] = '%',
  [54] = '^', [55] = '&', [56] = '*', [57] = '(', [48] = ')',
  [45] = '_', [61] = '+', [91] = '{', [93] = '}', [92] = '|',
  [59] = ':', [39] = '"', [44] = '<', [46] = '>', [47] = '?',
  [96] = '~',
}

-- 按鍵解析出來个標點字符；弗係標點就 nil
local function punct_char(key, kc)
  if key:shift() and SHIFT_PUNCT[kc] then
    return SHIFT_PUNCT[kc]
  end
  if PUNCT_KEYS[kc] then
    return string.char(kc)
  end
  return nil
end

-- 標點引擎親手上屏：清脫組編區（弗留殘餘指示空格），再 push
-- 標點本體並 commit——同選候選同一條路。弗好交畀前端 kRejected：
-- 安卓 Trime 對弗喫个鍵處理各樣，句讀會插到組編區前頭（光標
-- 跑到標點左邊），Shift 層个 ?! 干脆弗插、賸落个指示空格倒上屏。
local function commit_punct(ctx, ch)
  pcall(function()
    ctx:clear()
    ctx:push_input(ch)
    ctx:commit()
  end)
  log.info('lumozy punct [' .. ch .. ']')
  chars_since_start = chars_since_start + 1
  last_hist_text = ch
  ext_pending = true            -- 下個詞照樣前導空格
  if not cap_lock then
    cap_next = false
  end
end

-- 選詞之後个共同收尾：記字符數、關句首大寫（句末鍵当次除外）、
-- 推入「待輸入空格」指示（佢就是下個詞个分隔空格）。
-- 全部親手做，弗依賴通知。
local function after_commit(ctx)
  pcall(function()
    local e = ctx.commit_history:back()
    if e and e.text then
      chars_since_start = chars_since_start + #e.text
      last_hist_text = e.text
    end
  end)
  if not cap_lock then
    cap_next = false
  end
  -- 組編區還有剩餘輸入（分段選擇）辰光弗好挂指示空格——
  -- push_input 會接拉尾巴，壞脫後頭个輸入；分隔空格改由
  -- 過濾器拉非末段候選文本尾部補。
  pcall(function()
    if ctx.input == '' then
      ctx:push_input(' ')
    end
  end)
end

-- ============ 處理器：選詞收尾＋標點記賬＋大寫轉小寫 ============
-- 排拉 recognizer 前（q/x 反查鍵搶弗著）、speller 前
-- （大寫鍵必須先轉小寫再進組編區）。
function M.case_processor(key, env)
  if key:release() or key:ctrl() or key:alt() or key:super() or key:caps() then
    return 2  -- kNoop
  end
  -- 修飾鍵本生（Shift/Ctrl/Alt/Meta/Super 按下）：完全弗理。
  -- 弗然會落到底下个 ext_pending = false——按住 Shift 輸大寫辰光，
  -- Shift 按下事件恰好拿「點選提交後待補个前導空格」清脫，
  -- 兩輪選詞之間个空格就嘸脫哉。
  local mkc = key.keycode
  if mkc >= 0xFFE1 and mkc <= 0xFFEE then
    -- Shift 按下：記「粘滯 Shift」（釋放弗清，先按後放再敲字母
    -- 也算）；其餘修飾鍵弗理
    if not key:release() and (mkc == 0xFFE1 or mkc == 0xFFE2) then
      shift_armed = true
    end
    return 2
  end
  -- 本記鍵喫脫粘滯記號（ 衹作用一記字母；標點、空格、退格儕算清）
  local sticky = shift_armed
  shift_armed = false
  local ctx = env.engine.context
  local inp = ctx.input

  -- 註釋漢字恆用吳語漢字檔（開關已從菜單刪脫，此地強制開）
  if not ctx:get_option('varients_wy') then
    ctx:set_option('varients_wy', true)
  end

  -- 外部提交檢測：commit_history 出現新个非 thru 記錄＝有隻
  -- 提交（點選候選等）繞過了處理器，記賬並挂起「下詞前導空格」。
  -- thru＝引擎記錄个未處理按鍵（如直通標點），弗是提交，弗理。
  do
    local ok, ext = pcall(function()
      local h = ctx.commit_history
      if h:empty() then
        last_hist_text = nil
        return nil
      end
      local r = h:back()
      if r.type == 'thru' then return nil end
      if r.text == '' or r.text == last_hist_text then return nil end
      return r.text
    end)
    if ok and ext then
      last_hist_text = ext
      chars_since_start = chars_since_start + #ext
      if not cap_lock then
        cap_next = false
      end
      ext_pending = true
      log.info('lumozy ext-commit [' .. ext .. ']')
    end
  end

  local kc = key.keycode
  log.info('lumozy enter v1.13.0 kc=' .. kc .. ' inp=[' .. inp ..
    '] cap=' .. tostring(cap_next))

  -- 句末檢測：. ! ?、回車 → 下一詞首字母大寫
  -- （本鍵当次个上屏弗清 cap_next，故設 cap_lock）
  cap_lock = false
  local pch = punct_char(key, kc)
  if pch == '.' or pch == '!' or pch == '?' or kc == 13 or kc == 0xFF0D then
    cap_next = true
    cap_lock = true
    chars_since_start = 0
  end
  -- 組編中个「'」＝同文（tongwenfeng）主題組編中个 Shift 鍵
  -- （`composing: delimiter`，發个係分詞符弗係 Shift）——就地
  -- 征用：弗上屏，改掛「下一隻字母大寫」粘滯記號。本方案輸入
  -- 從弗需要小撇（正字法个撇由過濾器自動加），西文模式除外
  --（彼搭 ' 係真撇號）。組編區空个 ' 照舊按標點上屏。
  if kc == 39 and inp ~= '' and not ctx:get_option('ascii_mode') then
    shift_armed = true
    return 1
  end
  -- 組編區裏衹有「待輸入空格」指示个場化：
  --   標點 → 清脫指示（含誤打个），標點緊貼詞後再上屏
  --   回車 → 清脫，原始換行
  --   空格 → 再挂一隻（多格距離）
  --   退格 → 編輯器自然刪脫一隻指示空格
  --   字母 → 落下去正常進組編，指示空格隨詞一道上屏
  local spaces_only = inp ~= '' and inp:match('^%s*$') ~= nil
  if spaces_only then
    if kc == 0xFF08 then
      -- 退格刪指示空格：同步遞減字符計數（弗然「刪光可見詞」
      -- 之後計數還賸一截，重輸弗會恢復句首大寫）
      chars_since_start = chars_since_start - 1
      if chars_since_start < 0 then
        chars_since_start = 0
      end
      if chars_since_start == 0 then
        cap_next = true
      end
      return 2  -- 編輯器自然刪脫一隻空格
    end
    if pch then
      commit_punct(ctx, pch)  -- 清脫指示空格，標點緊貼詞後上屏
      return 1
    elseif kc == 13 or kc == 0xFF0D then
      pcall(function() ctx:clear() end)
      return 2
    elseif kc == 32 then
      pcall(function() ctx:push_input(' ') end)
      return 1
    end
    -- 別个鍵（字母、退格、數字等）落下去正常處理
  end

  -- 標點：引擎親手上屏（弗交畀前端 kRejected——安卓 Trime 對
  -- 弗喫个鍵處理各樣：句讀插到組編區前頭、Shift 層 ?! 弗插）。
  -- 組編中有詞就先擔詞上屏，再上標點；還有剩餘輸入就弗喫鍵，
  -- 照舊交畀前端（分段選詞个罕見場化）。
  if pch then
    if inp ~= '' then
      local ok = ctx:confirm_current_selection()
      log.info('lumozy punct confirm=' .. tostring(ok))
      -- 記賬（弗挂指示空格：標點馬上跟牢上屏）
      pcall(function()
        local e = ctx.commit_history:back()
        if e and e.text and e.text ~= last_hist_text then
          chars_since_start = chars_since_start + #e.text
          last_hist_text = e.text
        end
      end)
      if not cap_lock then
        cap_next = false
      end
    end
    if ctx.input == '' then
      commit_punct(ctx, pch)
      return 1
    end
    return 0  -- kRejected（剩餘輸入弗動）
  end

  -- 數字鍵選詞：弗攔，交畀 rime 个 selector——佢按「當前頁第幾個」
  -- 定位。弗好自家調 ctx:select(n)：librime 个 Select 用全局序號，
  -- 翻頁之後選會揀錯候選（整句候選一記頭上屏，剩餘部分廢脫）。
  -- 點選／數字選詞个提交由下頭个外部提交檢測補記賬。

  -- 空格鍵：組編中＝選詞（立即完成＋挂指示空格）；
  -- 非組編＝直通，用戶手動加个真實空格。
  if kc == 32 then
    if inp ~= '' then
      local ok = ctx:confirm_current_selection()
      log.info('lumozy space confirm=' .. tostring(ok))
      after_commit(ctx)
      return 1
    end
    return 2
  end

  -- 非組編退格：正文删一隻字符；刪到句首點＝回到句首，
  -- 重新打開自動大寫
  if kc == 0xFF08 and inp == '' then
    chars_since_start = chars_since_start - 1
    if chars_since_start <= 0 then
      chars_since_start = 0
      cap_next = true
    end
    return 2
  end

  resync(inp)
  if inp:sub(1, 1) == '/' then
    return 2  -- 符號查詢段（/xx），照原樣處理
  end
  local is_word_key = (kc >= 65 and kc <= 90)
    or (kc >= 97 and kc <= 122)
  if is_word_key then
    -- 點選提交之後个頭一隻字母：補推指示空格（分隔隨詞上屏）。
    -- 補完要刷新 inp——底下 caret 檢查用个還是按鍵開頭个舊值，
    -- 弗刷新就會誤判「光標弗拉末尾」擔大寫鍵放行到鏈尾，畀
    -- express_editor 个 DirectCommit 擔剛補个空格當正文提交脫。
    if ext_pending and inp == '' then
      pcall(function() ctx:push_input(' ') end)
      ext_pending = false
      orig_input = ' '
      inp = ctx.input
    end
    -- 大寫：A–Z 鍵碼；或者 Shift＋小寫鍵碼——安卓 Trime 粘滯
    -- Shift 送个是大寫意圖＋小寫鍵碼＋Shift 掩碼
    if kc >= 65 and kc <= 90
        or ((key:shift() or sticky) and kc >= 97 and kc <= 122) then
      if ctx.caret_pos ~= #inp then return 2 end
      local up = string.upper(string.char(kc))
      orig_input = (orig_valid(inp) and orig_input or inp) .. up
      ctx:push_input(string.lower(up))
      return 1  -- kAccepted
    elseif kc >= 97 and kc <= 122 or (kc == 39 and inp ~= '') then  -- a–z、'
      if ctx.caret_pos ~= #inp then return 2 end
      orig_input = (orig_valid(inp) and orig_input or inp) .. string.char(kc)
    end
  end
  ext_pending = false
  return 2
end

-- ============ 過濾器：漢字候選 ⇄ 拼音文互換 ============
-- 祇換 comment 恰是音節碼个候選；標點、反查（q/x 開頭）、
-- 用戶短語等原樣放行。同文本同註釋个重複行去脫
-- （代替 uniquifier——佢會拿同拼音文弗同漢字个兩行併掉）。
function M.romazy_filter(input, env)
  local ctx = env.engine.context
  local inp = ctx.input or ''
  local skip_all = inp:match('^q[a-z\']*$') ~= nil
    or inp:match('^x[hspnz]*$') ~= nil
  local orig = orig_valid(inp) and orig_input or inp
  -- 註釋開關：有註釋＝拼音文＋漢字；無註釋＝淨拼音文，
  -- 拼音文相同个候選合併成一條
  local show_comment = true
  pcall(function()
    -- rime 開關是布爾：false＝第一狀態（有註釋），true＝第二（無）
    if ctx:get_option('lumozy_comment') then
      show_comment = false
    end
  end)

  local seen = {}
  for cand in input:iter() do
    local code = cand.comment or ''
    if code == '' then
      local ok, g = pcall(function() return cand:get_genuine() end)
      if ok and g then code = g.comment or '' end
    end
    -- 特事特辦（弗改字音表）：
    --   ① 字音表裏「丼」个 don 嘸聲調 → 按 don2 处理，照常出拼音文
    --      （單字 `don` 搭組詞/句子候選裏个音節 `gnieu2'don` 儕算；
    --       %f frontier 保證弗會碰着 don2 本生）
    --   ② 符號條目「%」个 pheqsen → 「%」本體搭拼音文兩條候選並列
    if not skip_all then
      code = code:gsub('%f[%a]don%f[^%a%d]', 'don2')
    end
    if not skip_all and (cand.text or '') == '%' and code == 'pheqsen' then
      local typed_full = orig:sub(cand.start + 1, cand._end)
      local prefix_blank = inp:sub(1, cand.start):match('^%s*$') ~= nil
      local auto_cap = cap_next and prefix_blank and typed_full ~= ''
        and typed_full == typed_full:lower()
      local pe = typed_full ~= '' and typed_full or cand.preedit
      local k1 = '%\1pheqsen'
      if not seen[k1] then
        seen[k1] = true
        local c1 = Candidate(cand.type, cand.start, cand._end, '%',
                             (show_comment and 'pheqsen' or ''))
        c1.preedit = pe
        yield(c1)
      end
      local r0 = 'pheqsen'
      local k2 = show_comment and (r0 .. '\1%') or r0
      if not seen[k2] then
        seen[k2] = true
        local r = apply_case(r0, typed_full)
        if auto_cap then
          r = r:gsub('[a-z]', string.upper, 1)
        end
        local seg_sep = (cand._end < #inp) and ' ' or ''
        local c2 = Candidate(cand.type, cand.start, cand._end, r .. seg_sep,
                             (show_comment and '%' or ''))
        c2.preedit = pe
        yield(c2)
      end
    elseif skip_all or not is_code(code) then
      local key = (cand.text or '') .. '\1' .. code
      if not seen[key] then
        seen[key] = true
        yield(cand)
      end
    else
      local hanzi = cand.text
      local syls = split_code(code)
      local bare, tone = {}, {}
      for i, s in ipairs(syls) do
        bare[i] = s:gsub('[1-8]$', '')
        tone[i] = tonumber(s:match('[1-8]$') or '')
      end
      -- 敲入字母（該候選覆蓋个區間，保留大小寫，淨留字母）
      local typed_full = orig:sub(cand.start + 1, cand._end)
      local t = (typed_full:gsub('[^%a]', '')):lower()
      -- 逐音節揀原式／變體式；敲弗落（簡拼、容差）就原式
      local chosen = match_variant(bare, t)
      for i, b in ipairs(bare) do
        if not chosen or not chosen[i] then
          chosen = chosen or {}
          chosen[i] = b
        end
      end

      -- 分詞：句子候選按組件劃組，連續單字組件併作一個詞組
      -- （一眼詞敲進來、詞典裏嘸該讀音組合个場化），
      -- 多字詞典詞條各自成詞，詞搭詞之間空開。
      -- 注意：simplifier 會擔句子候選包成 shadow，to_sentence
      -- 必須對 get_genuine() 拆出來个本尊調。
      local counts = nil
      local target = cand
      local ok_g, genuine =
        pcall(function() return cand:get_genuine() end)
      if ok_g and genuine then target = genuine end
      local ok_s, sent = pcall(function() return target:to_sentence() end)
      if ok_s and sent then
        local ok_e, comps =
          pcall(function() return sent.entrys end)
        if ok_e and type(comps) == 'table' and #comps > 0 then
          local run, total, good = 0, 0, true
          counts = {}
          for _, comp in ipairs(comps) do
            local ok_t, ctext =
              pcall(function() return comp.text end)
            -- 漢字 text 个 # 是字節數，必須用 utf8.len 數字符
            local n = (ok_t and ctext) and (utf8.len(ctext) or 0) or 0
            if n <= 0 then good = false; break end
            if n == 1 then
              run = run + 1
            else
              if run > 0 then counts[#counts + 1] = run; run = 0 end
              counts[#counts + 1] = n
            end
            total = total + n
          end
          if run > 0 then counts[#counts + 1] = run end
          if not good or total ~= #syls then counts = nil end
        end
      end
      if not counts then counts = { #syls } end

      local groups = {}
      local idx = 1
      for _, n in ipairs(counts) do
        local forms = {}
        for i = 1, n do forms[i] = chosen[idx + i - 1] end
        groups[#groups + 1] = { forms = forms, tone = tone[idx] }
        idx = idx + n
      end
      local function rom_of(gs)
        local parts = {}
        for _, g in ipairs(gs) do
          local forms = {}
          for i, f in ipairs(g.forms) do forms[i] = f end
          parts[#parts + 1] = word_from_forms(forms, g.tone)
        end
        return table.concat(parts, ' ')
      end
      local rom = #groups > 0 and rom_of(groups) or nil

      -- 全讀音展開：用 simplifier 之前个原字查 reverse db，
      -- 按敲入字母枚舉全部匹配个讀音組合，列出所有拼法。
      local roms = {}
      if rom then
        roms[#roms + 1] = rom
        local orig_text = hanzi
        if target and target ~= cand then
          local ok_t, gt = pcall(function() return target.text end)
          if ok_t and gt and gt ~= '' then orig_text = gt end
        end
        local chars = utf8_chars(orig_text or '')
        local aligned = (#chars == #syls and #chars > 0)
        if aligned then
          local total = 0
          for _, n in ipairs(counts) do total = total + n end
          local use_counts = (total == #chars) and counts or { #chars }
          local have = { [rom] = true }
          for _, r in ipairs(expand_roms(chars, use_counts, t, 64)) do
            if r ~= '' and not have[r] then
              have[r] = true
              roms[#roms + 1] = r
            end
          end
          -- 簡拼等弗係完整拼寫个輸入：照舊按首字補異調
          if #roms == 1 then
            for _, rd in ipairs(char_readings(chars[1])) do
              if rd.bare == bare[1] and rd.tone ~= tone[1] then
                local g2 = {}
                for i, g in ipairs(groups) do g2[i] = g end
                g2[1] = { forms = groups[1].forms, tone = rd.tone }
                local r2 = rom_of(g2)
                if r2 and not have[r2] then
                  have[r2] = true
                  roms[#roms + 1] = r2
                end
              end
            end
          end
        end
      end

      -- 句首自動大寫：淨對「組編區首段」生效（前綴衹有空格），
      -- 且用戶全程敲小寫（親自敲个大寫永遠優先）。
      -- 分段選詞辰光後續各段弗好也大寫。
      local prefix_blank = inp:sub(1, cand.start):match('^%s*$') ~= nil
      local auto_cap = cap_next and prefix_blank and typed_full ~= ''
        and typed_full == typed_full:lower()
      -- 分段選擇：本候選弗喫完整个輸入（後頭還有剩餘），
      -- 即「詞之一」，上屏文本尾部補一隻空格——敲四段選四次
      -- 就出三隻空格，即四個詞。
      local seg_sep = (cand._end < #inp) and ' ' or ''
      for ri, r in ipairs(roms) do
        -- 有註釋：同樣拼音文弗同漢字各自成條；
        -- 無註釋：拼音文相同就合併（key 淨用拼音文）
        local key = show_comment and (r .. '\1' .. hanzi) or r
        if not seen[key] then
          seen[key] = true
          r = apply_case(r, typed_full)
          if auto_cap then
            r = r:gsub('[a-z]', string.upper, 1)
          end
          local nc = Candidate(cand.type, cand.start, cand._end,
                               r .. seg_sep,
                               (show_comment and hanzi or ''))
          if typed_full and typed_full ~= '' then
            nc.preedit = typed_full
          else
            nc.preedit = cand.preedit
          end
          yield(nc)
        end
      end
      if not rom and not seen[(cand.text or '') .. '\1' .. hanzi] then
        seen[(cand.text or '') .. '\1' .. hanzi] = true
        yield(cand)
      end
    end
  end
end

return M
