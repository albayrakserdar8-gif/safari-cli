// Run the shipped background script with fake Safari operations and no sockets.
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const events = new Proxy({}, {get: () => ({addListener() {}})});
let tabs = [{id: 7}], changes = 0, loads = 0, incognito = true;
const browser = {
  webRequest: events,
  webNavigation: events,
  tabs: {
    onCreated: events.onCreated, onRemoved: events.onRemoved,
    query: async () => tabs,
    update: async id => {
      assert.equal(agentTabs.get(1)?.has(id), true);
      loads++;
    }
  },
  windows: {
    create: async () => ({id: 2, tabs, incognito}),
    remove: async () => {},
    update: async () => changes++
  }
};
const source = fs.readFileSync('Extension/Safari MCP Bridge/Safari MCP Bridge Extension/Resources/background.js', 'utf8');
const {ops, agentTabs} = vm.runInNewContext(source + '\n;({ops,agentTabs})', {browser, TextEncoder, setInterval() {}});
(async () => {
  const request = {x:7, w:2, width:400, height:600};
  await assert.rejects(ops.resize(request,1));
  await ops.newpriv({url:'https://example.test/'},1);
  await ops.resize(request,1);
  await assert.rejects(ops.resize(request,2));
  tabs = [{id:7}, {id:8}];
  await assert.rejects(ops.resize(request,1));
  assert.equal(changes,1);
  incognito = false;
  await ops.newpriv({url:'https://example.test/'},1);
  assert.equal(loads,1);
  console.log('Extension ownership and private window checks passed');
})().catch(e => { console.error(e); process.exitCode=1; });
