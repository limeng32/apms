/**
 * APMS .trae Markdown filename convention checker.
 * See .trae/META.md §7. Dependency-free; read-only; Node >=18.
 */
import { readdirSync } from 'node:fs'
import { dirname, join, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const rootSpecial = new Set(['CUSTOM.md', 'INDEX.md', 'META.md', 'DESIGN.md', 'project-boundary.md'])
// Historical paths remain valid until a dedicated rename PR updates all references.
const legacy = new Set([
  'PERMISSION_DESIGN.md',
  'LOGIN_PAGE_DESIGN.md',
  'DASHBOARD_DESIGN.md',
  'documents/apms_ux_consistency_plan.md',
  'documents/batch_import_plan.md',
  'documents/dashboard_bigscreen_plan.md',
  'documents/demo_mode_maintenance.md',
  'documents/demo_mode_plan.md',
  'documents/designer_undo_import_plan.md',
  'documents/edition_split_plan.md',
  'documents/index_growth_plan.md',
  'documents/multi_entry_plan.md',
  'documents/rpa_assistant_plan.md',
  'documents/sms_login_hardening_plan.md',
  'documents/sms_login_plan.md',
  'documents/trial_demo_plan.md',
])
const kebabMd = /^[a-z][a-z0-9]*(?:-[a-z0-9]+)*\.md$/
const documentMd = /^[a-z][a-z0-9]*(?:-[a-z0-9]+)*-(?:plan|design|spec|guide|decision|record)\.md$/
const kebabDir = /^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$/
const violations = []
const acceptedLegacy = []
let checked = 0

function allowed(file) {
  const parts = file.split('/')
  const name = parts.at(-1)
  if (legacy.has(file)) {
    acceptedLegacy.push(file)
    return true
  }
  if (parts.length === 1) return rootSpecial.has(name)
  if (parts[0] === 'documents') return parts.length === 2 && documentMd.test(name)
  if (parts[0] === 'knowledge') {
    return parts.length >= 2 && parts.slice(1, -1).every(part => kebabDir.test(part)) && kebabMd.test(name)
  }
  if (parts[0] === 'skills') {
    if (parts.length === 3 && name === 'SKILL.md') return kebabDir.test(parts[1])
    return parts.length >= 4 && parts[2] === 'references'
      && kebabDir.test(parts[1]) && parts.slice(3, -1).every(part => kebabDir.test(part))
      && kebabMd.test(name)
  }
  return false // New Markdown categories require an explicit META rule.
}

function walk(dir) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    // The demo application is independently maintained and is not project governance.
    if (dir === root && entry.name === 'demoapp') continue
    const abs = join(dir, entry.name)
    if (entry.isDirectory()) walk(abs)
    else if (entry.isFile() && entry.name.toLowerCase().endsWith('.md')) {
      const file = relative(root, abs).split('\\').join('/')
      checked++
      if (!allowed(file)) violations.push(file)
    }
  }
}

walk(root)
console.log(`Markdown naming: ${checked} files checked, ${acceptedLegacy.length} historical exceptions, ${violations.length} violations`)
if (acceptedLegacy.length) console.log('Historical exceptions (non-blocking):\n' + acceptedLegacy.map(v => '  ' + v).join('\n'))
if (violations.length) {
  console.error('Invalid Markdown filenames:\n' + violations.map(v => '  ' + v).join('\n'))
  process.exitCode = 1
}
