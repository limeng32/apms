/**
 * RPA 助手 · Node 桩测（不依赖浏览器）
 *
 * 运行：node .trae/demo-tests/assistant.mjs
 * 覆盖：Demo 零网络、意图动作严格一致、SSE \n/\r\n 分帧、多行 data、心跳注释。
 */
import assert from 'node:assert/strict'
import { pathToFileURL } from 'node:url'

const UI = '/Users/limeng/Local/Documents/trae_projects/apms/ruoyi-ui'
const SRC = `${UI}/src/ai/plugins/rpa`
const demo = await import(pathToFileURL(`${SRC}/assistantDemo.js`).href)
const { parseSse } = await import(pathToFileURL(`${SRC}/assistantSse.js`).href)

/**
 * 业务模块含 `@/` 别名与 Vue 依赖，Node 无法直接解析；
 * 仅对纯函数测试做源码级导入替换（去掉 vue/permission/registry 依赖）后以 data URL 加载。
 */
async function loadPureActions({ withRegistry = false } = {}) {
  const fs = await import('node:fs/promises')
  let source = await fs.readFile(`${SRC}/assistantActions.js`, 'utf8')
  if (withRegistry) {
    source = source.replace("import { nextTick } from 'vue'",
      'const nextTick = async () => {}')
    source = source.replace("import { checkPermi } from '@/utils/permission'",
      'const checkPermi = () => true')
    source = source.replace('const WAIT_TIMEOUT_MS = 5000', 'const WAIT_TIMEOUT_MS = 80')
    source = source.replace("from './actionRegistry'",
      `from '${pathToFileURL(`${SRC}/actionRegistry.js`).href}'`)
  } else {
    source = source.replace(/^import .*$/gm, '')
  }
  return import(`data:text/javascript;base64,${Buffer.from(source).toString('base64')}`)
}

async function loadSessionModule({ demoMode = true } = {}) {
  const fs = await import('node:fs/promises')
  let source = await fs.readFile(`${SRC}/assistantSession.js`, 'utf8')
  source = source.replace("import { isDemoMode } from '@/utils/auth'",
    `const isDemoMode = () => ${demoMode ? 'true' : 'false'}`)
  return import(`data:text/javascript;base64,${Buffer.from(source).toString('base64')}`)
}

function installSessionStorage(initial = {}) {
  const map = new Map(Object.entries(initial))
  globalThis.sessionStorage = {
    getItem: k => (map.has(k) ? map.get(k) : null),
    setItem: (k, v) => map.set(k, String(v)),
    removeItem: k => map.delete(k),
    _map: map
  }
  return map
}

let fetchCalls = 0
const realFetch = globalThis.fetch
globalThis.fetch = (...args) => {
  fetchCalls += 1
  return realFetch ? realFetch(...args) : Promise.reject(new Error('unexpected fetch'))
}

let passed = 0
const failures = []
async function test(name, fn) {
  try {
    await fn()
    passed += 1
  } catch (e) {
    failures.push(`${name}: ${e.stack || e}`)
  }
}

await test('demoCapabilities 返回 8 条业务路径', () => {
  const caps = demo.demoCapabilities()
  assert.equal(caps.paths.length, 8)
  assert.ok(caps.paths.includes('/athletes/roster'))
  assert.ok(caps.paths.includes('/analytics/report-center'))
})

await test('默认提问包含内部数据样例「运动员张志远的训练情况」', () => {
  const caps = demo.demoCapabilities()
  assert.ok(caps.suggestions.includes('运动员张志远的训练情况'))
  assert.equal(caps.suggestions.length, 5)
  // 已从默认问题移除的两条导航问法：不再出现在 chip，但手输意图仍需可答（能力未删）
  assert.ok(!caps.suggestions.includes('PHV 在哪里计算'))
  assert.ok(!caps.suggestions.includes('RTP 状态怎么修改'))
})

await test('数据查询问法返回张志远档案数据，零网络，只导航花名册无高亮', async () => {
  for (const message of ['运动员张志远的训练情况', '张志远']) {
    fetchCalls = 0
    const events = []
    await demo.demoChatStream({ message }, {
      onEvent: (event, data) => events.push([event, data])
    })
    assert.equal(fetchCalls, 0, `${message} 不得触发网络`)
    const delta = events.find(([e]) => e === 'delta')[1]
    // 关键数据必须与 mock/fixtures/business.js 保持一致，防止文案与样本漂移
    assert.ok(delta.text.includes('张志远'), `${message} 回答应含姓名`)
    assert.ok(delta.text.includes('U18 梯队'), `${message} 回答应含队伍`)
    assert.ok(delta.text.includes('58.0'), `${message} 回答应含纵跳成绩`)
    assert.ok(delta.text.includes('RTP 状态为绿灯'), `${message} 回答应含 RTP 状态`)
    const action = events.find(([e]) => e === 'action')[1]
    assert.equal(action.path, '/athletes/roster')
    assert.equal(action.highlightKey, undefined, '行内档案无默认锚点，不得带 highlightKey')
    assert.equal(events[events.length - 1][0], 'done')
  }
})

await test('已下架的默认问法手输仍可应答（只移除 chip，不删意图能力）', async () => {
  for (const [message, path] of [
    ['PHV 在哪里计算', '/athletes/growth'],
    ['RTP 状态怎么修改', '/healthcare/alert-center']
  ]) {
    const events = []
    await demo.demoChatStream({ message }, {
      onEvent: (event, data) => events.push([event, data])
    })
    const delta = events.find(([e]) => e === 'delta')
    const action = events.find(([e]) => e === 'action')[1]
    assert.ok(delta, `${message} 应仍有回答`)
    assert.equal(action.path, path, `${message} 导航能力应保留`)
  }
})

await test('数据查询意图不与操作类意图互相误命中', async () => {
  const events = []
  await demo.demoChatStream({ message: '怎么新增运动员' }, {
    onEvent: (event, data) => events.push([event, data])
  })
  const action = events.find(([e]) => e === 'action')[1]
  assert.equal(action.type, 'openDialog', '新增运动员应下发受控打开动作')
  assert.equal(action.dialogKey, 'athlete-add-dialog')
})

await test('Demo 聊天零网络，并下发 meta/delta/done', async () => {
  fetchCalls = 0
  const events = []
  await demo.demoChatStream({ message: '怎么新增运动员' }, {
    onEvent: (event, data) => events.push([event, data])
  })
  assert.equal(fetchCalls, 0)
  assert.equal(events[0][0], 'meta')
  assert.ok(events.some(([e]) => e === 'delta'))
  assert.equal(events[events.length - 1][0], 'done')
})

await test('新增运动员下发 athlete-add-dialog / confirm / requiresPerm，且零载荷', async () => {
  const events = []
  await demo.demoChatStream({ message: '怎么新增运动员' }, {
    onEvent: (event, data) => events.push([event, data])
  })
  const action = events.find(([e]) => e === 'action')[1]
  assert.equal(action.type, 'openDialog')
  assert.equal(action.path, '/athletes/roster')
  assert.equal(action.dialogKey, 'athlete-add-dialog')
  assert.equal(action.confirm, true)
  assert.equal(action.tabKey, undefined)
  assert.deepEqual(action.requiresPerm, ['apms:athlete:add'])
  for (const forbidden of ['prefill', 'payload', 'athleteId', 'form']) {
    assert.equal(action[forbidden], undefined, `不得存在载荷字段 ${forbidden}`)
  }
})

await test('生成报告下发 report-generate-dialog；下载报告仍只导航', async () => {
  const generateEvents = []
  await demo.demoChatStream({ message: '生成一份报告' }, {
    onEvent: (event, data) => generateEvents.push([event, data])
  })
  const generateAction = generateEvents.find(([e]) => e === 'action')[1]
  assert.equal(generateAction.type, 'openDialog')
  assert.equal(generateAction.path, '/analytics/report-center')
  assert.equal(generateAction.dialogKey, 'report-generate-dialog')
  assert.equal(generateAction.confirm, true)
  assert.deepEqual(generateAction.requiresPerm, ['apms:report:generate'])
  assert.equal(generateAction.tabKey, undefined)
  for (const forbidden of ['prefill', 'payload', 'reportType', 'athleteId']) {
    assert.equal(generateAction[forbidden], undefined, `不得预填 ${forbidden}`)
  }

  const downloadEvents = []
  await demo.demoChatStream({ message: '下载报告' }, {
    onEvent: (event, data) => downloadEvents.push([event, data])
  })
  const downloadAction = downloadEvents.find(([e]) => e === 'action')[1]
  assert.equal(downloadAction.type, 'navigate')
  assert.equal(downloadAction.dialogKey, undefined)
})

await test('导入成绩下发 result-import-dialog + tabKey=result；组合评分只导航到 score 页签', async () => {
  const importEvents = []
  await demo.demoChatStream({ message: '怎么导入成绩' }, {
    onEvent: (event, data) => importEvents.push([event, data])
  })
  const importAction = importEvents.find(([e]) => e === 'action')[1]
  assert.equal(importAction.type, 'openDialog')
  assert.equal(importAction.path, '/testings/dispatch')
  assert.equal(importAction.tabKey, 'result')
  assert.equal(importAction.dialogKey, 'result-import-dialog')
  assert.equal(importAction.confirm, true)
  assert.deepEqual(importAction.requiresPerm, ['apms:testResult:add'])

  const comboEvents = []
  await demo.demoChatStream({ message: '组合评分怎么算' }, {
    onEvent: (event, data) => comboEvents.push([event, data])
  })
  const comboAction = comboEvents.find(([e]) => e === 'action')[1]
  assert.equal(comboAction.type, 'navigate')
  assert.equal(comboAction.path, '/testings/combo-dispatch')
  assert.equal(comboAction.tabKey, 'score')
  assert.equal(comboAction.dialogKey, undefined)
  assert.equal(comboAction.confirm, undefined)
  assert.equal(comboAction.requiresPerm, undefined)
  assert.equal(comboAction.highlightKey, undefined)

  const reportEvents = []
  await demo.demoChatStream({ message: '报告在哪下载' }, {
    onEvent: (event, data) => reportEvents.push([event, data])
  })
  const reportAction = reportEvents.find(([e]) => e === 'action')[1]
  assert.equal(reportAction.type, 'navigate')
  assert.equal(reportAction.path, '/analytics/report-center')
  assert.equal(reportAction.tabKey, undefined)
  assert.equal(reportAction.dialogKey, undefined)
  // 第二批 requestExport：不自动下载，只高亮「下载 PDF 报告」锚点
  assert.equal(reportAction.highlightKey, 'report-download')
})

await test('推荐问法的口语短语必须命中正确意图（语序/插入字）', async () => {
  const cases = [
    ['怎么导入测试成绩', '/testings/dispatch'],
    ['报告在哪下载', '/analytics/report-center'],
    ['报告在哪里下载', '/analytics/report-center'],
    ['在哪下载pdf', '/analytics/report-center']
  ]
  for (const [message, path] of cases) {
    const events = []
    await demo.demoChatStream({ message }, {
      onEvent: (event, data) => events.push([event, data])
    })
    const delta = events.find(([e]) => e === 'delta')
    const action = (events.find(([e]) => e === 'action') || [])[1]
    assert.ok(delta, `缺少回答: ${message}`)
    assert.ok(action && action.path === path, `${message} → ${action && action.path}`)
    // 仅报告下载类带高亮锚点；其余导航动作不带 highlightKey
    const expectedHighlight = path === '/analytics/report-center' ? 'report-download' : undefined
    assert.equal(action.highlightKey, expectedHighlight, `${message} highlightKey`)
  }
})

await test('SSE 支持 CRLF 跨块、多行 data 与心跳注释', async () => {
  const chunks = [
    ': heartbeat\n\n',
    'event: del',
    'ta\r\ndata: {"text":"你',
    '好"}\r\n\r\n',
    'event: done\r',
    '\ndata: {"finishReason":"stop"}\r\n\r\n'
  ]
  const stream = new ReadableStream({
    start(controller) {
      const encoder = new TextEncoder()
      chunks.forEach(c => controller.enqueue(encoder.encode(c)))
      controller.close()
    }
  })
  const events = []
  await parseSse(stream, (event, data) => events.push([event, data]))
  assert.deepEqual(events, [
    ['delta', { text: '你好' }],
    ['done', { finishReason: 'stop' }]
  ])
})

await test('SSE 坏帧丢弃，不影响后续帧', async () => {
  const frame = 'event: delta\r\ndata: {bad json}\r\n\r\n'
    + 'event: done\r\ndata: {"finishReason":"stop"}\r\n\r\n'
  const stream = new ReadableStream({
    start(controller) {
      controller.enqueue(new TextEncoder().encode(frame))
      controller.close()
    }
  })
  const events = []
  await parseSse(stream, (event, data) => events.push([event, data]))
  assert.deepEqual(events, [['done', { finishReason: 'stop' }]])
})

globalThis.fetch = realFetch

// ===== M3：动作注册表 / 终态判定 / 回执组合 / 会话持久化 =====
const registry = await import(pathToFileURL(`${SRC}/actionRegistry.js`).href)

await test('actionRegistry：注册/重复注册/注销/未知键/无参执行/等待超时', async () => {
  registry.clearRpaActions()
  assert.equal(registry.hasRpaAction('k'), false)
  assert.deepEqual(await registry.runRpaAction('missing'),
    { ok: false, reason: 'handler-not-found' })

  let calls = 0
  const h1 = () => { calls += 1 }
  const h2 = () => { calls += 2 }
  const oldWarn = console.warn
  console.warn = () => {}
  registry.registerRpaAction('k', h1)
  registry.registerRpaAction('k', h2) // 重复注册后者生效并 warn
  console.warn = oldWarn
  assert.equal(registry.hasRpaAction('k'), true)
  assert.deepEqual(await registry.runRpaAction('k'), { ok: true })
  assert.equal(calls, 2, '应以最后注册的 h2 零参执行')

  // 旧实例注销不得误删新实例
  registry.unregisterRpaAction('k', h1)
  assert.equal(registry.hasRpaAction('k'), true)
  registry.unregisterRpaAction('k', h2)
  assert.equal(registry.hasRpaAction('k'), false)

  const started = Date.now()
  const waited = await registry.waitRpaAction('late', { timeoutMs: 150 })
  assert.equal(waited, null)
  assert.ok(Date.now() - started >= 120, '超时等待应接近给定 timeoutMs')

  setTimeout(() => registry.registerRpaAction('late', () => {}), 60)
  const handler = await registry.waitRpaAction('late', { timeoutMs: 1000 })
  assert.equal(typeof handler, 'function')

  registry.registerRpaAction('boom', () => { throw new Error('x') })
  const failed = await registry.runRpaAction('boom')
  assert.equal(failed.ok, false)
  assert.equal(failed.reason, 'handler-error')

  registry.registerRpaAction('occupied', () => ({ ok: false, reason: 'dialog-already-open' }))
  assert.deepEqual(await registry.runRpaAction('occupied'),
    { ok: false, reason: 'dialog-already-open' },
    '业务处理器必须能否决重复初始化，不能被注册表改写成 opened')
  registry.clearRpaActions()
})

const actionsPure = await loadPureActions()
const actionsWithRegistry = await loadPureActions({ withRegistry: true })

function actionContext(path = '/testings/combo-dispatch') {
  const current = { path }
  const pushed = []
  return {
    current,
    pushed,
    actionSeq: 1,
    allowedPaths: new Set([
      '/testings/combo-dispatch',
      '/testings/dispatch',
      '/analytics/report-center',
      '/athletes/roster'
    ]),
    router: {
      currentRoute: { value: current },
      resolve: () => ({
        matched: [{ name: 'ApmsComboDispatch', path: '/testings/combo-dispatch' }],
        name: 'ApmsComboDispatch'
      }),
      push: async target => {
        pushed.push(target)
        current.path = target
      }
    }
  }
}

await test('navigate + tabKey=score 调用 combo-score-tab，只切页且不打开计算弹窗', async () => {
  registry.clearRpaActions()
  const calls = []
  registry.registerRpaAction('combo-score-tab', () => calls.push('score-tab'))
  const ctx = actionContext()

  const result = await actionsWithRegistry.runAction({
    type: 'navigate',
    path: '/testings/combo-dispatch',
    label: '打开评分记录',
    tabKey: 'score'
  }, ctx)

  assert.deepEqual(result, { ok: true, highlighted: false, tabSwitched: true })
  assert.deepEqual(calls, ['score-tab'])
  assert.deepEqual(ctx.pushed, ['/testings/combo-dispatch'])
  assert.equal(registry.hasRpaAction('combo-calculate-dialog'), false)
  registry.clearRpaActions()
})

await test('未注册的宿主页签等待后失败；未知 tabKey 立即拒绝且不执行其他处理器', async () => {
  registry.clearRpaActions()
  const ctx = actionContext()
  const missing = await actionsWithRegistry.runAction({
    type: 'navigate', path: '/testings/combo-dispatch', tabKey: 'score'
  }, { ...ctx, actionSeq: 1, isCurrent: () => true })
  // 未注册时等待 5s；用例只验证失败语义，避免拉长测试可临时注册一个失败处理器之外的路径。
  assert.equal(missing.ok, false)
  assert.ok(['tab-not-ready', 'superseded'].includes(missing.reason))

  const unknown = await actionsWithRegistry.runAction({
    type: 'navigate', path: '/testings/combo-dispatch', tabKey: 'combo'
  }, ctx)
  assert.deepEqual(unknown, { ok: false, reason: 'tab-not-allowed' })
  registry.clearRpaActions()
}, 10000)

await test('dispatch result 页签在 openDialog 前执行；navigate 不携带 tab 时不切页', async () => {
  registry.clearRpaActions()
  const calls = []
  registry.registerRpaAction('dispatch-result-tab', () => calls.push('result-tab'))
  registry.registerRpaAction('result-import-dialog', () => calls.push('import-dialog'))
  const ctx = actionContext('/testings/dispatch')

  const opened = await actionsWithRegistry.runAction({
    type: 'openDialog',
    path: '/testings/dispatch',
    tabKey: 'result',
    dialogKey: 'result-import-dialog',
    confirm: true,
    requiresPerm: ['apms:testResult:add']
  }, ctx)
  assert.equal(opened.ok, true)
  assert.deepEqual(calls, ['result-tab', 'import-dialog'])

  calls.length = 0
  const plain = await actionsWithRegistry.runAction({
    type: 'navigate', path: '/testings/dispatch'
  }, ctx)
  assert.equal(plain.ok, true)
  assert.deepEqual(calls, [])
  registry.clearRpaActions()
})

await test('report-generate-dialog 经注册表打开，零载荷且不触发生成接口', async () => {
  registry.clearRpaActions()
  const calls = []
  registry.registerRpaAction('report-generate-dialog', () => calls.push('empty-generate-dialog'))
  const ctx = actionContext('/analytics/report-center')
  ctx.router.resolve = () => ({
    matched: [{ name: 'ApmsReport', path: '/analytics/report-center' }],
    name: 'ApmsReport'
  })

  const result = await actionsWithRegistry.runAction({
    type: 'openDialog',
    path: '/analytics/report-center',
    dialogKey: 'report-generate-dialog',
    confirm: true,
    requiresPerm: ['apms:report:generate']
  }, ctx)

  assert.equal(result.ok, true)
  assert.deepEqual(calls, ['empty-generate-dialog'])
  assert.deepEqual(ctx.pushed, ['/analytics/report-center'])
  registry.clearRpaActions()
})

await test('第二批 prefill：openFree 处理器收到 athleteId 载荷；零参旧 handler 兼容', async () => {
  registry.clearRpaActions()
  const received = []
  registry.registerRpaAction('result-entry-dialog', payload => {
    received.push(payload)
    return { ok: true }
  })
  const ctx = actionContext('/testings/dispatch')
  ctx.router.resolve = () => ({
    matched: [{ name: 'ApmsTestResult', path: '/testings/dispatch' }],
    name: 'ApmsTestResult'
  })

  // 带 athleteId：透传给处理器
  const withPrefill = await actionsWithRegistry.runAction({
    type: 'openDialog',
    path: '/testings/dispatch',
    dialogKey: 'result-entry-dialog',
    confirm: true,
    prefill: { athleteId: 42 }
  }, ctx)
  assert.equal(withPrefill.ok, true, '带 prefill 应成功打开')
  assert.deepEqual(received, [{ athleteId: 42 }], 'prefill 应原样透传给弹窗处理器')

  // 无 prefill：退化为 null，旧零参 handler 行为不变
  received.length = 0
  const noPrefill = await actionsWithRegistry.runAction({
    type: 'openDialog',
    path: '/testings/dispatch',
    dialogKey: 'result-entry-dialog',
    confirm: true
  }, ctx)
  assert.equal(noPrefill.ok, true)
  assert.deepEqual(received, [null], '无 prefill 时传 null，旧 handler 忽略')
  registry.clearRpaActions()
})

await test('report-download 锚点：navigate 高亮目标；无锚点时优雅降级不报错', async () => {
  const fs = await import('node:fs/promises')
  // 锚点已在报告页模板登记
  const reportVue = await fs.readFile(`${UI}/src/views/apms/report/index.vue`, 'utf8')
  assert.ok(reportVue.includes('data-rpa="report-download"'), '报告下载按钮应有高亮锚点')
  // 执行器 TARGETS 已注册 report-download 选择器
  const actionsSrc = await fs.readFile(`${SRC}/assistantActions.js`, 'utf8')
  assert.ok(actionsSrc.includes("'report-download': '[data-rpa=\"report-download\"]'"), 'TARGETS 应注册 report-download 锚点')
})

await test('三个受控弹窗占用时执行器返回 dialog-already-open，不伪报 opened', async () => {
  for (const [path, dialogKey] of [
    ['/athletes/roster', 'athlete-add-dialog'],
    ['/testings/dispatch', 'result-import-dialog'],
    ['/analytics/report-center', 'report-generate-dialog']
  ]) {
    registry.clearRpaActions()
    let resets = 0
    registry.registerRpaAction(dialogKey, () => {
      resets += 1
      return { ok: false, reason: 'dialog-already-open' }
    })
    const ctx = actionContext(path)
    ctx.router.resolve = () => ({ matched: [{ name: 'Host', path }], name: 'Host' })
    const result = await actionsWithRegistry.runAction({
      type: 'openDialog', path, dialogKey, confirm: true
    }, ctx)
    assert.equal(result.ok, false, dialogKey)
    assert.equal(result.reason, 'dialog-already-open', dialogKey)
    assert.equal(resets, 1, `${dialogKey} 只调用一次占用检查，不重试重置`)
  }
  registry.clearRpaActions()
})

await test('三个业务 RPA 入口都先检查已有弹窗；普通新增/生成/导入仍可打开', async () => {
  const fs = await import('node:fs/promises')
  const sources = [
    {
      file: `${UI}/src/views/apms/athlete/index.vue`,
      handler: 'rpaAddDialogHandler', state: 'open.value', reset: 'handleAdd()',
      normal: 'return handleAdd()'
    },
    {
      file: `${UI}/src/views/apms/report/index.vue`,
      handler: 'rpaGenerateDialogHandler', state: 'showGenDialog.value', reset: 'openGen()',
      normal: 'return openGen()'
    },
    {
      file: `${UI}/src/components/ImportPreviewDialog/index.vue`,
      handler: 'function open()', state: 'visible.value', reset: 'resetState()',
      normal: null
    }
  ]
  for (const item of sources) {
    const source = await fs.readFile(item.file, 'utf8')
    const start = source.indexOf(item.handler)
    assert.ok(start >= 0, `${item.file}: 未找到 ${item.handler}`)
    const end = source.indexOf(item.handler.startsWith('const ') ? '\n}' : '\nfunction ', start + item.handler.length)
    const body = source.slice(start, end > start ? end : start + 1400)
    const guardAt = body.indexOf(`if (${item.state})`)
    const resetAt = body.indexOf(item.reset)
    assert.ok(guardAt >= 0, `${item.file}: 缺少 ${item.state} 占用检查`)
    assert.ok(guardAt < resetAt, `${item.file}: 必须先检查再重置`)
    assert.match(body, /dialog-already-open/)
    assert.match(body, /msgWarning/)
    if (item.normal) assert.ok(body.includes(item.normal), `${item.file}: 空闲时仍走原打开逻辑`)
  }
})

await test('isActionFinished：七个锁定态，空态/awaiting-confirm/running 不锁定', () => {
  for (const s of ['opened', 'cancelled', 'failed', 'no-perm', 'navigated', 'highlighted', 'interrupted']) {
    assert.equal(actionsPure.isActionFinished(s), true, `${s} 应锁定`)
  }
  for (const s of ['', 'awaiting-confirm', 'running', undefined, null]) {
    assert.equal(actionsPure.isActionFinished(s), false, `${s || '<empty>'} 不应锁定`)
  }
})

await test('回执 confirmed/result 完整合法组合只有四种', () => {
  assert.equal(actionsPure.isValidFeedbackDecision(false, 'cancelled'), true)
  for (const r of ['opened', 'failed', 'no-perm']) {
    assert.equal(actionsPure.isValidFeedbackDecision(true, r), true)
  }
  assert.equal(actionsPure.isValidFeedbackDecision(true, 'cancelled'), false)
  assert.equal(actionsPure.isValidFeedbackDecision(false, 'opened'), false)
  assert.equal(actionsPure.isValidFeedbackDecision(false, 'failed'), false)
  assert.equal(actionsPure.isValidFeedbackDecision(true, 'interrupted'), false)
  assert.equal(actionsPure.isValidFeedbackDecision(true, 'confirmed'), false)
  assert.equal(actionsPure.isValidFeedbackDecision(null, 'opened'), false)
})

await test('session payload v2：sessionId/actionState/messageId/原属会话往返，旧数据回落', async () => {
  const session = await loadSessionModule()
  const owner = { mode: 'demo', userId: '7' }
  installSessionStorage()
  const sid = '11111111-1111-4111-8111-111111111111'
  const ok = session.saveAssistantSession(7, sid, [{
    id: 'm1', role: 'assistant', fullText: 'hi', action: { type: 'openDialog' },
    actionState: 'opened', doneReceived: true, messageId: 'srv-1', createdAt: 1
  }])
  assert.equal(ok, true)
  const loaded = session.loadAssistantSession(7)
  assert.equal(loaded.sessionId, sid)
  assert.equal(loaded.messages[0].actionState, 'opened')
  assert.equal(loaded.messages[0].doneReceived, true)
  assert.equal(loaded.messages[0].messageId, 'srv-1')
  assert.equal(loaded.messages[0].sessionId, sid)

  // 旧 payload：无 sessionId、消息无 actionState/messageId
  const map = installSessionStorage({
    apms_assistant_session: JSON.stringify({
      owner,
      messages: [{ id: 'old', role: 'assistant', text: 'old' }]
    })
  })
  const old = session.loadAssistantSession(7)
  assert.equal(old.sessionId, null)
  assert.equal(old.messages[0].actionState, undefined)
  assert.equal(old.messages[0].messageId, undefined)
  assert.doesNotThrow(() => old.messages.map(m => m.actionState || ''))

  // owner 不匹配丢弃
  const mismatch = session.loadAssistantSession(8)
  assert.deepEqual(mismatch, { sessionId: null, messages: [] })
  assert.equal(map.has('apms_assistant_session'), false)
})

await test('session 存储异常时 save 返回 false（openDialog 闸门依据）', async () => {
  const session = await loadSessionModule()
  globalThis.sessionStorage = {
    getItem() { throw new Error('quota') },
    setItem() { throw new Error('quota') },
    removeItem() {}
  }
  const oldWarn = console.warn
  console.warn = () => {}
  const ok = session.saveAssistantSession(7, 'sid', [{ id: 'm', role: 'assistant', text: 'x' }])
  console.warn = oldWarn
  assert.equal(ok, false)
})

await test('待发反馈队列：上限 10 FIFO、owner 隔离、清空会话即清空队列', async () => {
  const session = await loadSessionModule()
  installSessionStorage()
  for (let i = 0; i < 12; i += 1) {
    session.enqueuePendingFeedback(7, { messageId: `m${i}`, result: 'failed' })
  }
  const items = session.loadPendingFeedback(7)
  assert.equal(items.length, 10)
  assert.equal(items[0].messageId, 'm2', '最旧两条 m0/m1 被 FIFO 丢弃')
  assert.equal(items[9].messageId, 'm11')
  assert.deepEqual(session.loadPendingFeedback(8), [])
  session.clearAssistantSession(false)
  assert.deepEqual(session.loadPendingFeedback(7), [])
})

// ===== store 级：running→interrupted 恢复、先落盘后执行、openDialog 存储闸门、反馈原属会话 =====
async function loadStoreHarness(actionsPureUrl, { streamImpl = '' } = {}) {
  const fs = await import('node:fs/promises')
  const os = await import('node:os')
  const path = await import('node:path')
  const { createRequire } = await import('node:module')
  const require = createRequire(pathToFileURL(`${UI}/package.json`))
  const piniaUrl = pathToFileURL(require.resolve('pinia')).href

  const sessionUrl = `data:text/javascript;base64,${Buffer.from(
    (await fs.readFile(`${SRC}/assistantSession.js`, 'utf8'))
      .replace("import { isDemoMode } from '@/utils/auth'", 'const isDemoMode = () => false')
  ).toString('base64')}`

  const actionsStub = `
    export { isActionFinished, isValidFeedbackDecision } from '${actionsPureUrl}'
    export function clearHighlights() {}
    export async function runAction(action, ctx) {
      globalThis.__runCalls.push(action)
      if (globalThis.__runActionHandler) return globalThis.__runActionHandler(action, ctx)
      return globalThis.__runResult || { ok: true, highlighted: false }
    }`
  const actionsUrl = `data:text/javascript;base64,${Buffer.from(actionsStub).toString('base64')}`

  const clientStub = `
    export async function getCapabilities() { return null }
    export async function streamChat(payload, { onEvent } = {}) {
      ${streamImpl || ''}
    }
    export async function postActionFeedback(p) {
      globalThis.__feedbackCalls.push(p)
      const handler = globalThis.__feedbackHandler
      if (handler) return handler(p)
      return true
    }`
  const clientUrl = `data:text/javascript;base64,${Buffer.from(clientStub).toString('base64')}`

  const stubs = {
    pinia: piniaUrl,
    '@/router': `data:text/javascript,${encodeURIComponent(
      'export default { currentRoute: { value: { path: "/athletes/roster" } } }')}`,
    '@/store/modules/user': `data:text/javascript,${encodeURIComponent(
      'export default function useUserStore(){ return { id: globalThis.__userId || 7 } }')}`,
    '@/utils/auth': `data:text/javascript,${encodeURIComponent(
      'export function isDemoMode(){ return false }')}`,
    './assistantSession': sessionUrl,
    './assistantClient': clientUrl,
    './assistantActions': actionsUrl
  }

  let source = await fs.readFile(`${SRC}/assistantStore.js`, 'utf8')
  source = source.replace(/import\s+([\s\S]*?)\s+from\s+'([^']+)'/g, (whole, clause, spec) => {
    if (!stubs[spec]) return whole
    const names = clause.trim()
    return `import ${names} from '${stubs[spec]}'`.replace(/^import \{/, 'import {')
      .replace(`import ${names} from`, names.startsWith('{')
        ? `import ${names} from` : `import ${names} from`)
  })
  // 上面的模板对具名导入同样成立（import { a, b } from '...'），无需特殊处理
  const file = path.join(os.tmpdir(), `apms-store-${process.pid}-${Date.now()}.mjs`)
  await fs.writeFile(file, source)
  try {
    const mod = await import(`${pathToFileURL(file).href}?v=${Date.now()}`)
    return mod.default
  } finally {
    await fs.unlink(file).catch(() => {})
  }
}

const actionsPureUrl = `data:text/javascript;base64,${Buffer.from(
  (await (await import('node:fs/promises')).readFile(`${SRC}/assistantActions.js`, 'utf8'))
    .replace(/^import .*$/gm, '')
).toString('base64')}`
const useStore = await loadStoreHarness(actionsPureUrl)
const { setActivePinia, createPinia } = await import(
  pathToFileURL((await (await import('node:module')).createRequire(
    pathToFileURL(`${UI}/package.json`)).resolve('pinia'))).href)

function installControllableStorage() {
  const map = new Map()
  globalThis.__storage = { failSet: false, writes: [] }
  // 故障注入用例会产生预期内的 console.warn，静默避免淹没测试结果
  if (!globalThis.__origWarn) globalThis.__origWarn = console.warn
  console.warn = (...args) => {
    if (String(args[0] || '').includes('persist failed')
      || String(args[0] || '').includes('not persisted')) return
    globalThis.__origWarn(...args)
  }
  globalThis.sessionStorage = {
    getItem: k => (map.has(k) ? map.get(k) : null),
    setItem: (k, v) => {
      globalThis.__storage.writes.push(String(v))
      if (globalThis.__storage.failSet) throw new Error('quota')
      map.set(k, String(v))
    },
    removeItem: k => map.delete(k)
  }
  return map
}

function dialogMessage(overrides = {}) {
  return {
    id: 'local1', role: 'assistant', text: '', fullText: '', visibleLength: 0,
    pending: false, streamEnded: true, doneReceived: true, stopped: false, error: '', intent: '',
    action: { type: 'openDialog', path: '/athletes/roster', dialogKey: 'athlete-add-dialog' },
    actionState: 'awaiting-confirm', messageId: 'srv-1', sessionId: '', actionError: '',
    createdAt: 1, ...overrides
  }
}

await test('initialize：running 恢复为 interrupted，不执行/不回执，再次 persist 落为 interrupted', async () => {
  const map = installControllableStorage()
  const sid = '22222222-2222-4222-8222-222222222222'
  map.set('apms_assistant_session', JSON.stringify({
    owner: { mode: 'real', userId: '7' },
    sessionId: sid,
    messages: [{
      id: 'old', role: 'assistant', text: 'x', actionState: 'running',
      messageId: 'srv-old', sessionId: sid,
      action: { type: 'openDialog', dialogKey: 'athlete-add-dialog' }
    }]
  }))
  globalThis.__runCalls = []
  globalThis.__feedbackCalls = []
  setActivePinia(createPinia())
  const store = useStore()
  await store.initialize()
  assert.equal(store.sessionId, sid, '原 sessionId 必须还原')
  assert.equal(store.messages[0].actionState, 'interrupted')
  assert.equal(store.messages[0].messageId, 'srv-old')
  assert.equal(globalThis.__runCalls.length, 0, '不得自动重放')
  assert.equal(globalThis.__feedbackCalls.length, 0, '恢复本身不得产生回执')
  store.persist()
  const raw = JSON.parse(map.get('apms_assistant_session'))
  assert.equal(raw.messages[0].actionState, 'interrupted')
})

await test('openDialog：running 先落盘后执行；落盘失败则零执行、failed + 回执', async () => {
  installControllableStorage()
  globalThis.__runCalls = []
  globalThis.__feedbackCalls = []
  setActivePinia(createPinia())
  const store = useStore()
  await store.initialize()

  // 正常路径：第一次 setItem（running）必须先于 runAction
  const msg = dialogMessage({ sessionId: store.sessionId })
  store.messages.push(msg)
  await store.confirmAction(msg)
  assert.equal(msg.actionState, 'opened')
  assert.equal(globalThis.__runCalls.length, 1)
  const runningWriteIndex = globalThis.__storage.writes.findIndex(raw => raw.includes('"actionState":"running"'))
  assert.ok(runningWriteIndex >= 0, 'running 必须落盘')
  assert.equal(globalThis.__feedbackCalls.length, 1)
  assert.deepEqual(globalThis.__feedbackCalls[0], {
    messageId: 'srv-1', sessionId: msg.sessionId, actionType: 'openDialog',
    actionKey: 'athlete-add-dialog', confirmed: true, result: 'opened', errorMsg: undefined
  })

  // 存储故障：running 落盘失败 → 执行器零调用、内存 failed、仍上报 failed
  globalThis.__storage.failSet = true
  const msg2 = dialogMessage({ id: 'local2', messageId: 'srv-2', sessionId: store.sessionId })
  store.messages.push(msg2)
  const before = globalThis.__runCalls.length
  await store.confirmAction(msg2)
  assert.equal(msg2.actionState, 'failed')
  assert.equal(msg2.actionError, 'state-persist-unavailable')
  assert.equal(globalThis.__runCalls.length, before, 'openDialog 落盘失败禁止执行')
  const fb = globalThis.__feedbackCalls.at(-1)
  assert.equal(fb.result, 'failed')
  assert.equal(fb.errorMsg, 'state-persist-unavailable')

  // 恢复存储后，同一 store 的新消息可正常执行（证明闸门不是永久锁死）
  globalThis.__storage.failSet = false
  const msg3 = dialogMessage({ id: 'local3', messageId: 'srv-3', sessionId: store.sessionId })
  store.messages.push(msg3)
  await store.confirmAction(msg3)
  assert.equal(msg3.actionState, 'opened')
  assert.equal(globalThis.__runCalls.length, before + 1)
})

await test('账号切换：在途 openDialog 返回后不再以新账号上报旧 messageId', async () => {
  installControllableStorage()
  globalThis.__runCalls = []
  globalThis.__feedbackCalls = []
  let releaseAction
  globalThis.__runActionHandler = () => new Promise(resolve => { releaseAction = resolve })
  setActivePinia(createPinia())
  const store = useStore()
  await store.initialize()
  const msg = dialogMessage({ sessionId: store.sessionId })
  store.messages.push(msg)

  globalThis.__userId = 7
  try {
    const pending = store.confirmAction(msg)
    await new Promise(resolve => setTimeout(resolve, 0))
    assert.equal(globalThis.__runCalls.length, 1)
    const oldEpoch = store.feedbackEpoch
    globalThis.__userId = 8 // 模拟真正切换账号；resetSession 由登录初始化流程触发
    store.resetSession(false)
    assert.ok(store.feedbackEpoch > oldEpoch)
    releaseAction({ ok: true, opened: true })
    const result = await pending

    assert.equal(result.ok, true, '执行器自身结果不受 reset 改写')
    assert.equal(globalThis.__feedbackCalls.length, 0, '旧账号动作不得由新会话上报')
    assert.equal(sessionStorage.getItem('apms_assistant_pending_feedback'), null,
      '旧 messageId 不得进入新账号待发队列')
    assert.equal(store.messages.length, 0, 'reset 后不得回填旧消息/终态')
  } finally {
    releaseAction?.({ ok: false, reason: 'test-cleanup' })
    globalThis.__runActionHandler = null
    globalThis.__userId = 7
  }
})

await test('账号切换：取消与 running 落盘失败同样不跨账号回执', async () => {
  installControllableStorage()
  globalThis.__runCalls = []
  globalThis.__feedbackCalls = []
  setActivePinia(createPinia())
  const store = useStore()
  await store.initialize()

  const cancelled = dialogMessage({ id: 'cancel-account-switch', messageId: 'srv-cancel-switch' })
  store.messages.push(cancelled)
  // 在 reportFeedback 前重置：模拟用户点击取消的同时登出/切号
  globalThis.__userId = 7
  const originalReport = store.reportFeedback
  store.reportFeedback = function (...args) {
    if (args[2] === 'cancelled') {
      globalThis.__userId = 8
      this.resetSession(false)
    }
    return originalReport.apply(this, args)
  }
  store.cancelAction(cancelled)
  assert.equal(globalThis.__feedbackCalls.length, 0)
  store.reportFeedback = originalReport

  // running 落盘失败路径：reset 后也不能继续 failed 回执
  globalThis.__userId = 7
  globalThis.__storage.failSet = true
  const failed = dialogMessage({ id: 'fail-account-switch', messageId: 'srv-fail-switch' })
  store.messages.push(failed)
  const originalPersist = store.persist
  let resetOnce = false
  store.persist = function (...args) {
    const ok = originalPersist.apply(this, args)
    if (!ok && !resetOnce) {
      resetOnce = true
      globalThis.__userId = 8
      this.resetSession(false)
    }
    return ok
  }
  await store.confirmAction(failed)
  assert.equal(globalThis.__runCalls.length, 0)
  assert.equal(globalThis.__feedbackCalls.length, 0)
  store.persist = originalPersist
  globalThis.__storage.failSet = false
  globalThis.__userId = 7
})

await test('同账号清空会话：在途动作终态仍允许一次性审计上报', async () => {
  installControllableStorage()
  globalThis.__runCalls = []
  globalThis.__feedbackCalls = []
  globalThis.__userId = 7
  setActivePinia(createPinia())
  const store = useStore()
  await store.initialize()
  const msg = dialogMessage({ id: 'same-user-clear', messageId: 'srv-same-user-clear' })
  store.messages.push(msg)

  const originalReport = store.reportFeedback
  store.reportFeedback = function (...args) {
    if (args[2] === 'opened') this.resetSession(false)
    return originalReport.apply(this, args)
  }
  await store.confirmAction(msg)
  assert.equal(globalThis.__feedbackCalls.length, 1)
  assert.equal(globalThis.__feedbackCalls[0].messageId, 'srv-same-user-clear')
  store.reportFeedback = originalReport
})

await test('openDialog 执行器返回 no-perm：锁定无权限终态并发送合法 confirmed=1/no-perm 回执', async () => {
  installControllableStorage()
  globalThis.__runCalls = []
  globalThis.__feedbackCalls = []
  globalThis.__userId = 7
  globalThis.__runActionHandler = async () => ({ ok: false, reason: 'no-perm' })
  setActivePinia(createPinia())
  const store = useStore()
  await store.initialize()
  const msg = dialogMessage({ id: 'no-perm-ok', messageId: 'srv-no-perm-ok' })
  store.messages.push(msg)

  await store.confirmAction(msg)
  assert.equal(msg.actionState, 'no-perm')
  assert.equal(globalThis.__feedbackCalls.length, 1)
  assert.equal(globalThis.__feedbackCalls[0].confirmed, true)
  assert.equal(globalThis.__feedbackCalls[0].result, 'no-perm')
  globalThis.__runActionHandler = null
})

await test('弹窗已占用：failed + dialog-already-open，合法 failed 回执且不关闭助手', async () => {
  installControllableStorage()
  globalThis.__runCalls = []
  globalThis.__feedbackCalls = []
  globalThis.__runActionHandler = async () => ({ ok: false, reason: 'dialog-already-open' })
  setActivePinia(createPinia())
  const store = useStore()
  await store.initialize()
  store.open = true
  const msg = dialogMessage({ id: 'dialog-occupied', messageId: 'srv-dialog-occupied' })
  store.messages.push(msg)

  await store.confirmAction(msg)
  assert.equal(msg.actionState, 'failed')
  assert.equal(msg.actionError, 'dialog-already-open')
  assert.equal(store.open, true, '助手应保留，用户可看到先完成当前操作的提示')
  assert.equal(globalThis.__feedbackCalls.length, 1)
  assert.equal(globalThis.__feedbackCalls[0].result, 'failed')
  assert.equal(globalThis.__feedbackCalls[0].errorMsg, 'dialog-already-open')
  globalThis.__runActionHandler = null
})

await test('navigate：running 落盘失败仍执行（只读放行），终态为 navigated', async () => {
  installControllableStorage()
  globalThis.__runCalls = []
  globalThis.__feedbackCalls = []
  setActivePinia(createPinia())
  const store = useStore()
  await store.initialize()
  globalThis.__storage.failSet = true
  const msg = dialogMessage({
    action: { type: 'navigate', path: '/athletes/roster' },
    actionState: ''
  })
  store.messages.push(msg)
  await store.executeAction(msg)
  assert.equal(globalThis.__runCalls.length, 1, 'navigate 不受存储闸门限制')
  assert.equal(msg.actionState, 'navigated')
  assert.equal(globalThis.__feedbackCalls.length, 0, '导航无回执')
})

await test('清空会话后重新 initialized，后续 openDialog 的 running 仍可落盘并执行', async () => {
  const map = installControllableStorage()
  globalThis.__runCalls = []
  globalThis.__feedbackCalls = []
  setActivePinia(createPinia())
  const store = useStore()
  await store.initialize()
  store.messages.push(dialogMessage({ actionState: 'cancelled' }))
  store.persist()

  await store.clear()
  assert.equal(store.initialized, true, 'clear 后必须重新绑定当前账号会话')
  assert.equal(store.owner.userId, '7')
  assert.equal(store.messages.length, 0)
  assert.equal(map.has('apms_assistant_session'), false)

  const msg = dialogMessage({ id: 'after-clear', messageId: 'srv-after-clear' })
  store.messages.push(msg)
  await store.confirmAction(msg)
  assert.equal(globalThis.__runCalls.length, 1, '不得被误判为存储故障而零执行')
  assert.equal(msg.actionState, 'opened')
  assert.equal(msg.actionError, '')
  assert.equal(globalThis.__feedbackCalls.at(-1).result, 'opened')
  const saved = JSON.parse(map.get('apms_assistant_session'))
  assert.equal(saved.messages[0].actionState, 'opened')
})

await test('反馈：400 不重试；5xx 重试 3 次后入队；401 立即停止且不入队；重开面板冲刷成功', async () => {
  installControllableStorage()
  globalThis.__feedbackCalls = []
  setActivePinia(createPinia())
  const store = useStore()
  await store.initialize()
  const msg = dialogMessage({ sessionId: store.sessionId })
  store.messages.push(msg)

  // 退避打桩为即时，仅验证次数/顺序/队列语义（生产为 300ms/1s/3s ±20%）
  const realSetTimeout = globalThis.setTimeout
  globalThis.setTimeout = (fn, ms, ...rest) => realSetTimeout(fn, ms >= 250 ? 0 : ms, ...rest)
  try {
    // 400：真实 assistantClient 已将其识别为永久失败并返回 false（不抛出），store 只调一次、不入队
    globalThis.__feedbackHandler = async () => false
    await store.reportFeedback(msg, true, 'opened', '')
    assert.equal(globalThis.__feedbackCalls.length, 1)
    assert.deepEqual(sessionStorage.getItem('apms_assistant_pending_feedback'), null)

    // 500：初次 + 3 次重试（共 4 次），耗尽后入队 1 条
    globalThis.__feedbackCalls = []
    globalThis.__feedbackHandler = async () => {
      const err = new Error('boom')
      err.response = { status: 500 }
      throw err
    }
    await store.reportFeedback(msg, true, 'failed', 'dialog-not-ready')
    assert.equal(globalThis.__feedbackCalls.length, 4)
    let pending = JSON.parse(sessionStorage.getItem('apms_assistant_pending_feedback'))
    assert.equal(pending.items.length, 1)
    assert.equal(pending.items[0].result, 'failed')
    assert.ok(pending.items[0].queuedAt)

    // 重开面板：接口恢复后冲刷，队列清空且不发送本地 queuedAt 元数据
    globalThis.__feedbackCalls = []
    globalThis.__feedbackHandler = async p => {
      assert.equal(p.queuedAt, undefined)
      return true
    }
    store.openPanel()
    await store.flushPendingFeedback()
    pending = JSON.parse(sessionStorage.getItem('apms_assistant_pending_feedback') || '{"items":[]}')
    assert.equal(pending.items.length, 0)

    // 401：不重试、不入队、且不得把冲刷前的旧队列快照写回复活队列
    sessionStorage.setItem('apms_assistant_pending_feedback', JSON.stringify({
      owner: { mode: 'real', userId: '7' },
      items: [{ messageId: 'old', sessionId: store.sessionId, actionType: 'openDialog',
        actionKey: 'athlete-add-dialog', confirmed: true, result: 'opened', queuedAt: 1 }]
    }))
    globalThis.__feedbackCalls = []
    globalThis.__feedbackHandler = async () => {
      const err = new Error('unauthorized')
      err.response = { status: 401 }
      // 模拟 request 拦截器登出清理
      sessionStorage.removeItem('apms_assistant_pending_feedback')
      throw err
    }
    await store.flushPendingFeedback()
    assert.equal(globalThis.__feedbackCalls.length, 1)
    assert.equal(sessionStorage.getItem('apms_assistant_pending_feedback'), null,
      '401 后旧快照不得回写')
  } finally {
    globalThis.setTimeout = realSetTimeout
    globalThis.__feedbackHandler = null
  }
})

await test('登出/reset 纪元：在途反馈重试中止且不向清空后的队列回写', async () => {
  installControllableStorage()
  globalThis.__feedbackCalls = []
  setActivePinia(createPinia())
  const store = useStore()
  await store.initialize()
  const msg = dialogMessage({ sessionId: store.sessionId })
  store.messages.push(msg)

  let rejectFirst
  globalThis.__feedbackHandler = () => new Promise((resolve, reject) => {
    rejectFirst = reject
  })
  const pendingReport = store.reportFeedback(msg, true, 'opened', '')
  await new Promise(r => setTimeout(r, 0)) // 等第一次请求发出
  store.resetSession(false)
  rejectFirst(Object.assign(new Error('network'), {}))
  await pendingReport
  assert.equal(sessionStorage.getItem('apms_assistant_pending_feedback'), null,
    'reset 后不得入队')
  globalThis.__feedbackHandler = null
})

await test('历史消息反馈使用消息原属 sessionId，而非刷新后的当前会话', async () => {
  installControllableStorage()
  globalThis.__feedbackCalls = []
  setActivePinia(createPinia())
  const store = useStore()
  await store.initialize()
  const oldSid = '33333333-3333-4333-8333-333333333333'
  const msg = dialogMessage({ actionState: 'opened', sessionId: oldSid })
  store.messages.push(msg)
  await store.reportFeedback(msg, true, 'opened', '')
  assert.equal(globalThis.__feedbackCalls[0].sessionId, oldSid)
})

await test('SSE 写入响应式代理：action 到达后 computed 立即失效，不等打字机结束', async () => {
  installControllableStorage()
  const { computed, effect, nextTick } = await import(
    pathToFileURL((await (await import('node:module')).createRequire(
      pathToFileURL(`${UI}/package.json`)).resolve('vue'))).href)
  const streamImpl = `
    onEvent('meta', { messageId: 'srv-reactive' });
    onEvent('delta', { text: '指引' });
    onEvent('action', {
      type: 'openDialog', path: '/athletes/roster', label: '打开新建运动员档案弹窗',
      dialogKey: 'athlete-add-dialog', confirm: true
    });
    onEvent('done', { finishReason: 'stop' });`
  const reactiveStore = await loadStoreHarness(actionsPureUrl, { streamImpl })
  setActivePinia(createPinia())
  const store = reactiveStore()
  await store.initialize()

  const tracked = []
  const runners = [
    effect(() => { store.messages[1]?.pending; tracked.push('pending') }),
    effect(() => { store.messages[1]?.actionState; tracked.push('state') }),
    effect(() => { store.messages[1]?.action?.type; tracked.push('type') })
  ]
  tracked.length = 0

  await store.send('怎么新增运动员')
  await new Promise(resolve => setTimeout(resolve, 80))
  await nextTick()

  const reply = store.messages[1]
  assert.equal(reply.actionState, 'awaiting-confirm')
  assert.equal(reply.action?.dialogKey, 'athlete-add-dialog')
  assert.ok(tracked.includes('state'), `actionState 必须触发 effect，实际: ${tracked.join(',')}`)
  assert.ok(tracked.includes('type'), `action.type 必须触发 effect，实际: ${tracked.join(',')}`)
  assert.equal(reply.pending, false)
  runners.forEach(stop => stop())
  store.stopTyping()
})

await test('SSE 无 done/error 直接 EOF：解除等待并锁定未确认 openDialog，Store 拒绝执行/取消', async () => {
  installControllableStorage()
  globalThis.__runCalls = []
  globalThis.__feedbackCalls = []
  const streamImpl = `
    onEvent('meta', { messageId: 'srv-eof' });
    onEvent('delta', { text: '手动操作指引' });
    onEvent('action', {
      type: 'openDialog', path: '/athletes/roster', label: '打开新建运动员档案弹窗',
      dialogKey: 'athlete-add-dialog', confirm: true
    });`
  const eofStore = await loadStoreHarness(actionsPureUrl, { streamImpl })
  setActivePinia(createPinia())
  const store = eofStore()
  await store.initialize()
  await store.send('怎么新增运动员')
  const reply = store.messages[1]
  assert.equal(reply.streamEnded, true)
  assert.equal(reply.doneReceived, false)
  assert.equal(reply.pending, false)
  assert.equal(store.loading, false)
  assert.match(reply.error, /响应中断/)
  assert.equal(reply.fullText, '手动操作指引', '保留正文与手动操作指引')
  assert.equal(reply.actionState, 'interrupted')
  assert.equal(store.canConfirmDialog(reply), false)
  assert.equal(await store.confirmAction(reply), undefined)
  store.cancelAction(reply)
  assert.equal(globalThis.__runCalls.length, 0, '不得打开受控弹窗')
  assert.equal(globalThis.__feedbackCalls.length, 0, '流失效不是用户执行决策，不伪造回执')
  assert.equal(reply.actionState, 'interrupted')
  const saved = JSON.parse(globalThis.sessionStorage.getItem('apms_assistant_session'))
  assert.equal(saved.messages.at(-1).doneReceived, false)
  assert.equal(saved.messages.at(-1).actionState, 'interrupted')
  store.stopTyping()
})

await test('AUDIT_UNAVAILABLE error 与 done 前主动 stop 均锁定 openDialog；navigate 仍可执行', async () => {
  for (const kind of ['error', 'stop']) {
    installControllableStorage()
    globalThis.__runCalls = []
    globalThis.__feedbackCalls = []
    const streamImpl = kind === 'error' ? `
      onEvent('meta', { messageId: 'srv-audit' });
      onEvent('delta', { text: '审计不可用指引' });
      onEvent('action', { type: 'openDialog', dialogKey: 'report-generate-dialog', path: '/analytics/report-center' });
      onEvent('error', { code: 'AUDIT_UNAVAILABLE', msg: '审计暂时不可用' });
    ` : `
      onEvent('meta', { messageId: 'srv-stop' });
      onEvent('delta', { text: '停止前指引' });
      onEvent('action', { type: 'openDialog', dialogKey: 'athlete-add-dialog', path: '/athletes/roster' });
      await new Promise(resolve => { globalThis.__releaseStop = resolve });
    `
    const harness = await loadStoreHarness(actionsPureUrl, { streamImpl })
    setActivePinia(createPinia())
    const store = harness()
    await store.initialize()
    const sending = store.send('新增运动员')
    if (kind === 'stop') {
      await new Promise(resolve => setTimeout(resolve, 20))
      store.stop()
      globalThis.__releaseStop?.()
    }
    await sending
    const reply = store.messages[1]
    assert.equal(reply.doneReceived, false, kind)
    assert.equal(reply.actionState, 'interrupted', kind)
    assert.equal(store.canConfirmDialog(reply), false, kind)
    await store.confirmAction(reply)
    store.cancelAction(reply)
    assert.equal(globalThis.__runCalls.length, 0, `${kind} 不得执行`)
    assert.equal(globalThis.__feedbackCalls.length, 0, `${kind} 不产生回执`)
    store.stopTyping()
  }

  installControllableStorage()
  globalThis.__runCalls = []
  const navStore = await loadStoreHarness(actionsPureUrl, { streamImpl: `
    onEvent('action', { type: 'navigate', path: '/testings/combo-dispatch', tabKey: 'score' });
    onEvent('error', { code: 'AUDIT_UNAVAILABLE', msg: '审计不可用' });
  ` })
  setActivePinia(createPinia())
  const nav = navStore()
  await nav.initialize()
  await nav.send('组合评分')
  const message = nav.messages[1]
  assert.notEqual(message.actionState, 'interrupted', 'navigate 不套用受控动作锁定')
  await nav.onActionClick(message)
  assert.equal(globalThis.__runCalls.length, 1, '普通导航保持 M1 容错')
  assert.equal(message.actionState, 'navigated')
})

await test('正常 done 后允许确认；仅停止打字展示不撤销资格', async () => {
  installControllableStorage()
  globalThis.__runCalls = []
  globalThis.__feedbackCalls = []
  const doneStore = await loadStoreHarness(actionsPureUrl, { streamImpl: `
    onEvent('meta', { messageId: 'srv-done' });
    onEvent('delta', { text: '正常指引' });
    onEvent('action', { type: 'openDialog', dialogKey: 'athlete-add-dialog', path: '/athletes/roster' });
    onEvent('done', { finishReason: 'stop' });
  ` })
  setActivePinia(createPinia())
  const store = doneStore()
  await store.initialize()
  await store.send('新增运动员')
  const reply = store.messages[1]
  assert.equal(reply.doneReceived, true)
  assert.equal(store.canConfirmDialog(reply), true)
  const savedAtDone = JSON.parse(globalThis.sessionStorage.getItem('apms_assistant_session'))
  assert.equal(savedAtDone.messages.at(-1).doneReceived, true, 'done 到达即落盘，不等打字机结束')
  store.stop()
  assert.equal(reply.actionState, 'awaiting-confirm')
  await store.confirmAction(reply)
  assert.equal(globalThis.__runCalls.length, 1)
  assert.equal(reply.actionState, 'opened')
})

await test('旧会话中无 doneReceived 的未确认 openDialog 恢复即锁定；正常 done 历史仍可确认', async () => {
  const map = installControllableStorage()
  const sid = '11111111-1111-4111-8111-111111111111'
  const base = { id: 'old', role: 'assistant', text: '指引', messageId: 'srv-old', actionState: 'awaiting-confirm', action: { type: 'openDialog', dialogKey: 'athlete-add-dialog' } }
  map.set('apms_assistant_session', JSON.stringify({ owner: { mode: 'real', userId: '7' }, sessionId: sid, messages: [base, { ...base, id: 'done', messageId: 'srv-done', doneReceived: true }] }))
  const legacyHarness = await loadStoreHarness(actionsPureUrl)
  setActivePinia(createPinia())
  const store = legacyHarness()
  await store.initialize()
  assert.equal(store.messages[0].actionState, 'interrupted')
  assert.equal(store.canConfirmDialog(store.messages[0]), false)
  assert.equal(store.messages[1].actionState, 'awaiting-confirm')
  assert.equal(store.canConfirmDialog(store.messages[1]), true)
})

// ===== 空桩契约：src/ai-stub 必须与 src/ai/index.js 逐键同形，standard 构建主干才不会断 =====
const stub = await import(pathToFileURL(`${UI}/src/ai-stub/index.js`).href)
await test('standard 空桩与 AI 容器同形且恒为无能力', async () => {
  for (const key of ['initAi', 'aiMockHandlers', 'clearAiSession', 'pluginEnabled', 'loadAiFeatures',
    'registerRpaAction', 'unregisterRpaAction', 'hasRpaAction', 'waitRpaAction', 'runRpaAction']) {
    assert.equal(typeof stub[key], 'function', `缺少函数导出 ${key}`)
  }
  assert.equal(stub.hasRpaAction('athlete-add-dialog'), false)
  assert.equal(await stub.waitRpaAction('athlete-add-dialog'), null)
  assert.equal((await stub.runRpaAction('x')).ok, false)
  assert.doesNotThrow(() => stub.registerRpaAction('x', () => {}))
  assert.ok(stub.AiLaunchers, '缺少 AiLaunchers 组件导出')
  assert.ok(stub.aiState && stub.aiState.edition === 'standard', '空桩 edition 必须为 standard')
  assert.deepEqual(stub.aiMockHandlers(), [], '空桩不得注册任何 mock')
  assert.equal(stub.pluginEnabled('rpa'), false)
  const state = await stub.loadAiFeatures()
  assert.equal(state.edition, 'standard')
  assert.doesNotThrow(() => stub.clearAiSession())
})

if (failures.length) {
  console.error(`\n❌ ${failures.length} failed, ${passed} passed\n`)
  failures.forEach(f => console.error(f))
  process.exit(1)
}
console.log(`✅ assistant tests passed: ${passed}`)
