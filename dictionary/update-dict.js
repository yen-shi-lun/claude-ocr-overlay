/**
 * Claude Desktop 中文翻譯字典 - 自動化更新工具（整合 OCR Overlay）
 *
 * 用法：
 *   node update-dict.js              # 標準模式（讀 add-translations.txt 並合併）
 *   node update-dict.js --check      # 檢查未翻譯項目
 *   node update-dict.js --interactive  # 互動模式（命令列輸入）
 *
 * 流程：
 *   1. 讀取 add-translations.txt 的待加入項目 → 合併進 translations-web-ui.txt
 *   2. 載入三層字典（優先序由低到高）：
 *      a. 原生 UI（en-US.json + src/zh-TW.json）
 *      b. 網頁 UI（translations-web-ui.txt）
 *      c. 使用者偏好（ocr-overlay/user-overrides.json）  ← 最優先
 *   3. 合併後輸出到：
 *      - claude-zh-dict-ocr.txt（OCR 文字格式）
 *      - claude-zh-dict.tsv（試算表用）
 *      - claude-zh-dict.json（程式用）
 *      - ocr-overlay/translations.json  ← PowerShell OCR 浮層工具使用
 */

'use strict';

const fs = require('fs');
const path = require('path');
const readline = require('readline');

// ─── 路徑 ──────────────────────────────────────────────────────────────────
const WORK_DIR     = __dirname;
const PROJECT_ROOT = path.dirname(WORK_DIR); // 上一層為 release 根目錄
const PENDING_FILE = path.join(WORK_DIR, 'add-translations.txt');
const WEB_UI_FILE  = path.join(WORK_DIR, 'translations-web-ui.txt');
// 原生 UI 翻譯（選填）：若不存在則跳過原生 UI 來源
const NATIVE_ZH    = path.join(PROJECT_ROOT, 'native-translations', 'zh-TW.json');

// 動態查詢 Claude 安裝路徑（避免 Claude 版本更新後路徑改變壞掉）
const NATIVE_EN    = findClaudeEnUsJsonPath();

function findClaudeEnUsJsonPath() {
  const { spawnSync } = require('child_process');

  // 方法 1：透過 Get-AppxPackage 查 MSIX 安裝（最可靠）
  if (process.platform === 'win32') {
    try {
      const r = spawnSync('powershell', [
        '-NoProfile', '-NonInteractive', '-Command',
        '(Get-AppxPackage | Where-Object { $_.Name -eq "Claude" } | Select-Object -First 1).InstallLocation'
      ], { encoding: 'utf8', timeout: 10000 });
      const loc = (r.stdout || '').trim();
      if (loc) {
        const candidate = path.join(loc, 'app', 'resources', 'en-US.json');
        if (fs.existsSync(candidate)) return candidate;
      }
    } catch { /* 繼續嘗試 */ }

    // 方法 2：Squirrel 安裝版本（官網下載版）
    const local = process.env.LOCALAPPDATA || path.join(os.homedir(), 'AppData', 'Local');
    const squirrelBase = path.join(local, 'AnthropicClaude');
    if (fs.existsSync(squirrelBase)) {
      const versions = fs.readdirSync(squirrelBase)
        .filter(n => /^app-\d/.test(n))
        .sort().reverse();
      for (const v of versions) {
        const candidate = path.join(squirrelBase, v, 'resources', 'en-US.json');
        if (fs.existsSync(candidate)) return candidate;
      }
    }

    // 方法 3：直接掃 WindowsApps（任何版本）
    const wa = 'C:\\Program Files\\WindowsApps';
    if (fs.existsSync(wa)) {
      try {
        // Anthropic 的 MSIX 發佈商雜湊（屬於公開資訊，從 Get-AppxPackage 可查得）
        const dirs = fs.readdirSync(wa).filter(n => /^Claude_[\d.]+_x64__/.test(n));
        for (const d of dirs) {
          const candidate = path.join(wa, d, 'app', 'resources', 'en-US.json');
          if (fs.existsSync(candidate)) return candidate;
        }
      } catch { /* 沒權限就跳過 */ }
    }
  }

  // macOS / Linux
  const macPaths = [
    '/Applications/Claude.app/Contents/Resources/en-US.json',
    path.join(os.homedir(), 'Applications', 'Claude.app', 'Contents', 'Resources', 'en-US.json'),
  ];
  for (const p of macPaths) {
    if (fs.existsSync(p)) return p;
  }

  return null;
}

const OCR_DIR      = path.join(PROJECT_ROOT, 'ocr-overlay');
const USER_OVERRIDES = path.join(OCR_DIR, 'user-overrides.json');
const OCR_DICT_OUT = path.join(OCR_DIR, 'translations.json');

const OUT_OCR_TXT = path.join(WORK_DIR, 'claude-zh-dict-ocr.txt');
const OUT_TSV     = path.join(WORK_DIR, 'claude-zh-dict.tsv');
const OUT_JSON    = path.join(WORK_DIR, 'claude-zh-dict.json');

const ARCHIVE_DIR = path.join(WORK_DIR, '.archive');

// ─── 工具：解析「英文一行、中文一行」格式 ────────────────────────────────

function parsePairsFromText(content) {
  const lines = content.split(/\r?\n/);
  const pairs = [];
  const warnings = [];
  let pendingEn = null;

  for (let i = 0; i < lines.length; i++) {
    const trimmed = lines[i].trim();
    if (!trimmed || trimmed.startsWith('#')) {
      if (pendingEn !== null) {
        warnings.push(`第 ${i} 行附近：「${pendingEn}」沒有對應的中文翻譯`);
        pendingEn = null;
      }
      continue;
    }
    if (pendingEn === null) {
      pendingEn = trimmed;
    } else {
      pairs.push({ en: pendingEn, zh: trimmed });
      pendingEn = null;
    }
  }
  if (pendingEn !== null) {
    warnings.push(`最後一行：「${pendingEn}」沒有對應的中文翻譯`);
  }
  return { pairs, warnings };
}

// ─── 載入網頁 UI 主字典 ───────────────────────────────────────────────────

function loadWebDict() {
  if (!fs.existsSync(WEB_UI_FILE)) return new Map();
  const content = fs.readFileSync(WEB_UI_FILE, 'utf8');
  const { pairs } = parsePairsFromText(content);
  const dict = new Map();
  for (const { en, zh } of pairs) dict.set(en, zh);
  return dict;
}

// ─── 載入原生 UI 翻譯 ─────────────────────────────────────────────────────

function loadNativeDict() {
  if (!NATIVE_EN) {
    console.log('  ℹ 找不到 Claude 的 en-US.json（Claude 可能未安裝或路徑變更）');
    return new Map();
  }
  if (!fs.existsSync(NATIVE_EN)) {
    console.log(`  ℹ ${NATIVE_EN} 不存在`);
    return new Map();
  }
  if (!fs.existsSync(NATIVE_ZH)) {
    console.log(`  ℹ src/zh-TW.json 不存在`);
    return new Map();
  }
  console.log(`  載入原生 UI：${NATIVE_EN}`);
  const en = JSON.parse(fs.readFileSync(NATIVE_EN, 'utf8'));
  const zh = JSON.parse(fs.readFileSync(NATIVE_ZH, 'utf8'));
  const dict = new Map();
  for (const k of Object.keys(en)) {
    if (k.startsWith('_')) continue;
    if (zh[k]) dict.set(en[k], zh[k]);
  }
  return dict;
}

// ─── 載入使用者偏好覆寫 ──────────────────────────────────────────────────

function loadUserOverrides() {
  if (!fs.existsSync(USER_OVERRIDES)) return new Map();
  try {
    const obj = JSON.parse(fs.readFileSync(USER_OVERRIDES, 'utf8'));
    const dict = new Map();
    for (const [en, zh] of Object.entries(obj)) {
      if (typeof zh === 'string') dict.set(en, zh);
    }
    return dict;
  } catch (e) {
    console.warn(`  ⚠ user-overrides.json 解析失敗：${e.message}`);
    return new Map();
  }
}

// ─── 將新翻譯追加到 translations-web-ui.txt ─────────────────────────────

function appendToWebUI(newPairs) {
  if (newPairs.length === 0) return;

  const now = new Date().toISOString().slice(0, 16).replace('T', ' ');
  const block = [
    '',
    '# ═══════════════════════════════════════',
    `#  自動加入於 ${now}`,
    '# ═══════════════════════════════════════',
    '',
  ];

  for (const { en, zh } of newPairs) {
    block.push(en);
    block.push(zh);
    block.push('');
  }

  fs.appendFileSync(WEB_UI_FILE, block.join('\r\n'), 'utf8');
}

// ─── 封存已處理的 add-translations.txt ──────────────────────────────────

function archivePending() {
  if (!fs.existsSync(PENDING_FILE)) return;

  if (!fs.existsSync(ARCHIVE_DIR)) fs.mkdirSync(ARCHIVE_DIR);

  const ts = new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19);
  const archivedPath = path.join(ARCHIVE_DIR, `add-translations-${ts}.txt`);
  fs.copyFileSync(PENDING_FILE, archivedPath);

  const header = `# ════════════════════════════════════════════════════════════════
#  新翻譯加入區
# ════════════════════════════════════════════════════════════════
#
#  用法：在這裡加入新的英中對照，然後雙擊 "更新字典.bat"
#  格式：
#     英文一行
#     繁體中文一行
#     （空行分隔下一組）
#
#  以 # 開頭的行會被略過（當作註解）
#
# ════════════════════════════════════════════════════════════════
#  上次更新已封存到：.archive/${path.basename(archivedPath)}
# ════════════════════════════════════════════════════════════════

`;
  fs.writeFileSync(PENDING_FILE, header, 'utf8');
}

// ─── 產出字典檔 ────────────────────────────────────────────────────────────

function buildDictionary() {
  const nativeDict = loadNativeDict();
  const webDict    = loadWebDict();
  const userDict   = loadUserOverrides();

  // 合併順序（後者覆寫前者）：
  // 原生 UI（底層）→ 網頁 UI（中層）→ 使用者偏好（最頂層）
  const merged = new Map();
  for (const [k, v] of nativeDict) merged.set(k, v);
  for (const [k, v] of webDict)    merged.set(k, v);
  for (const [k, v] of userDict)   merged.set(k, v);

  console.log(`  原生 UI：${nativeDict.size} 條`);
  console.log(`  網頁 UI：${webDict.size} 條`);
  console.log(`  使用者偏好：${userDict.size} 條`);
  console.log(`  合併總數：${merged.size} 條`);

  // 統計使用者覆寫了多少自動條目
  let overridden = 0;
  for (const [k] of userDict) {
    if (nativeDict.has(k) || webDict.has(k)) overridden++;
  }
  if (overridden > 0) {
    console.log(`  （其中 ${overridden} 條為使用者偏好覆寫）`);
  }

  // 依英文長度由長到短排序（OCR 長片語優先匹配）
  const sortedDesc = [...merged.entries()].sort((a, b) => {
    if (b[0].length !== a[0].length) return b[0].length - a[0].length;
    return a[0].localeCompare(b[0]);
  });

  // 依字母排序（給 JSON 用，便於閱讀）
  const sortedAlpha = [...merged.entries()].sort((a, b) => a[0].localeCompare(b[0]));

  // 1. OCR txt（給人讀的字典）
  const ocrLines = [
    `# Claude Desktop 完整 UI 翻譯字典`,
    `# 共 ${merged.size} 條，依英文長度由長到短排序`,
    `# 自動生成於 ${new Date().toLocaleString('zh-TW')}`,
    '',
  ];
  for (const [en, zh] of sortedDesc) {
    ocrLines.push(en, zh, '');
  }
  fs.writeFileSync(OUT_OCR_TXT, ocrLines.join('\r\n'), 'utf8');

  // 2. TSV
  const tsvLines = ['English\tTraditional Chinese\tLength'];
  for (const [en, zh] of sortedDesc) {
    tsvLines.push(`${en}\t${zh}\t${en.length}`);
  }
  fs.writeFileSync(OUT_TSV, tsvLines.join('\r\n'), 'utf8');

  // 3. JSON（依字母排序，可讀性高）
  const jsonObj = {};
  for (const [en, zh] of sortedAlpha) jsonObj[en] = zh;
  fs.writeFileSync(OUT_JSON, JSON.stringify(jsonObj, null, 2), 'utf8');

  // 4. OCR Overlay 工具用的 translations.json
  //    PowerShell 的 hashtable 不分大小寫，需先去除大小寫重複
  if (fs.existsSync(OCR_DIR)) {
    const seenLowercase = new Map(); // key (lowercase) → preferred entry
    const dupes = [];

    // 優先序：使用者覆寫 > 網頁 UI > 原生 UI（與合併順序一致，後面的覆蓋前面）
    for (const [en, zh] of sortedAlpha) {
      const lower = en.toLowerCase();
      if (seenLowercase.has(lower)) {
        const prev = seenLowercase.get(lower);
        dupes.push(`"${prev.en}" vs "${en}"`);
        // 偏好使用者覆寫的版本
        if (userDict.has(en) && !userDict.has(prev.en)) {
          seenLowercase.set(lower, { en, zh });
        }
      } else {
        seenLowercase.set(lower, { en, zh });
      }
    }

    const ocrJsonObj = {};
    for (const { en, zh } of [...seenLowercase.values()].sort((a, b) => a.en.localeCompare(b.en))) {
      ocrJsonObj[en] = zh;
    }

    fs.writeFileSync(OCR_DICT_OUT, JSON.stringify(ocrJsonObj, null, 2), 'utf8');
    console.log(`  ✓ ocr-overlay/translations.json 已更新（${Object.keys(ocrJsonObj).length} 條）`);
    if (dupes.length > 0) {
      console.log(`  ℹ 跳過大小寫重複 ${dupes.length} 條：${dupes.slice(0, 3).join(', ')}${dupes.length > 3 ? '...' : ''}`);
    }
  } else {
    console.log(`  ℹ ocr-overlay/ 目錄不存在，略過 OCR 浮層字典同步`);
  }

  return merged.size;
}

// ─── 互動模式 ─────────────────────────────────────────────────────────────

async function interactiveMode() {
  console.log('\n進入互動模式（輸入空白英文時結束）：');
  console.log('');

  const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
  const ask = (q) => new Promise(r => rl.question(q, r));

  const newPairs = [];
  while (true) {
    const en = (await ask('英文：')).trim();
    if (!en) break;
    const zh = (await ask('中文：')).trim();
    if (!zh) {
      console.log('  ⚠ 未輸入中文，略過此條');
      continue;
    }
    newPairs.push({ en, zh });
    console.log(`  ✓ 已收到：「${en}」→「${zh}」\n`);
  }
  rl.close();

  return newPairs;
}

// ─── 檢查模式（找出未翻譯項目）─────────────────────────────────────────

function checkMode() {
  console.log('\n檢查未翻譯項目...\n');

  if (fs.existsSync(NATIVE_EN) && fs.existsSync(NATIVE_ZH)) {
    const en = JSON.parse(fs.readFileSync(NATIVE_EN, 'utf8'));
    const zh = JSON.parse(fs.readFileSync(NATIVE_ZH, 'utf8'));
    const missing = [];
    for (const k of Object.keys(en)) {
      if (k.startsWith('_')) continue;
      if (!zh[k]) missing.push({ key: k, en: en[k] });
    }
    console.log(`【原生 UI】未翻譯：${missing.length} 條`);
    for (const m of missing.slice(0, 20)) {
      console.log(`  • ${m.en}`);
    }
    if (missing.length > 20) console.log(`  ...（還有 ${missing.length - 20} 條）`);
  }

  if (fs.existsSync(PENDING_FILE)) {
    const content = fs.readFileSync(PENDING_FILE, 'utf8');
    const { warnings } = parsePairsFromText(content);
    if (warnings.length) {
      console.log(`\n【add-translations.txt】問題：${warnings.length} 條`);
      for (const w of warnings) console.log(`  ⚠ ${w}`);
    }
  }

  if (fs.existsSync(USER_OVERRIDES)) {
    const userDict = loadUserOverrides();
    console.log(`\n【使用者偏好】共 ${userDict.size} 條覆寫`);
  }
}

// ─── 主流程 ────────────────────────────────────────────────────────────────

async function main() {
  const args = process.argv.slice(2);

  console.log('');
  console.log('╔══════════════════════════════════════════════╗');
  console.log('║  Claude 中文翻譯字典 - 自動化更新工具         ║');
  console.log('╚══════════════════════════════════════════════╝');

  if (args.includes('--check')) {
    checkMode();
    return;
  }

  let newPairs = [];

  if (args.includes('--interactive')) {
    newPairs = await interactiveMode();
  } else {
    console.log('\n【1/3】 讀取 add-translations.txt...');
    if (fs.existsSync(PENDING_FILE)) {
      const content = fs.readFileSync(PENDING_FILE, 'utf8');
      const { pairs, warnings } = parsePairsFromText(content);
      newPairs = pairs;
      console.log(`  找到 ${newPairs.length} 條新翻譯`);
      if (warnings.length) {
        console.log(`  ⚠ ${warnings.length} 條沒有中文配對：`);
        warnings.forEach(w => console.log(`    • ${w}`));
      }
    } else {
      console.log('  add-translations.txt 不存在，僅重建字典');
    }
  }

  if (newPairs.length > 0) {
    console.log(`\n【2/3】 合併 ${newPairs.length} 條新翻譯到 translations-web-ui.txt...`);
    appendToWebUI(newPairs);
    console.log('  ✓ 已加入主字典');
    archivePending();
    console.log('  ✓ add-translations.txt 已清空（封存到 .archive/）');
  } else {
    console.log('\n【2/3】 沒有新翻譯要合併');
  }

  console.log('\n【3/3】 重建字典檔案...');
  const total = buildDictionary();

  console.log('');
  console.log('╔══════════════════════════════════════════════╗');
  console.log('║              ✓ 更新完成！                    ║');
  console.log('╠══════════════════════════════════════════════╣');
  console.log(`║  字典總條目數：${String(total).padEnd(31)}║`);
  console.log('╚══════════════════════════════════════════════╝');
  console.log('');
  console.log('產出檔案：');
  console.log(`  • claude-zh-dict-ocr.txt        (字典文字版)`);
  console.log(`  • claude-zh-dict.tsv            (試算表用)`);
  console.log(`  • claude-zh-dict.json           (程式用)`);
  console.log(`  • ocr-overlay/translations.json (OCR 浮層工具 ← 立即生效)`);
  console.log('');
  console.log('注意：');
  console.log('  • 您的偏好翻譯放在 ocr-overlay/user-overrides.json');
  console.log('  • 該檔在合併時會覆蓋自動生成的條目（保留您的偏好）');
  console.log('  • 想修改某條翻譯偏好，直接編輯 user-overrides.json');
  console.log('');
}

main().catch(err => {
  console.error('\n✗ 失敗：', err.message);
  console.error(err.stack);
  process.exit(1);
});
